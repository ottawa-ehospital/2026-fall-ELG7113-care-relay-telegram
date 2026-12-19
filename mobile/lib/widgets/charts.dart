import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../theme.dart';

/// Small charts for the Insights tab, drawn directly (no chart package): they follow the current palette.

/// A number with a label and an icon.
class StatTile extends StatelessWidget {
  const StatTile({super.key, required this.icon, required this.label, required this.value, required this.color, this.hint});
  final IconData icon;
  final String label, value;
  final Color color;
  final String? hint;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(10)),
            child: Icon(icon, size: 18, color: color),
          ),
          const SizedBox(height: 10),
          Text(value, style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: AppColors.text)),
          Text(label, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
          if (hint != null) Text(hint!, style: TextStyle(fontSize: 11, color: color)),
        ]),
      );
}

/// A coloured dot with a label, for chart legends.
class LegendDot extends StatelessWidget {
  const LegendDot(this.color, this.label, {super.key});
  final Color color;
  final String label;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(fontSize: 12, color: AppColors.muted)),
      ]);
}

/// Activity per day: three bars per day (received, sent, your requests).
class ActivityChart extends StatelessWidget {
  const ActivityChart({super.key, required this.days, this.height = 170});
  final List<DayCount> days;
  final double height;

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  @override
  Widget build(BuildContext context) {
    final colors = [AppColors.srcSurgeonB, AppColors.outgoing, AppColors.srcSurgeonA];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(
          painter: _BarsPainter(
            groups: [for (final d in days) [d.received, d.sent, d.requests]],
            colors: colors,
            grid: AppColors.border,
            label: AppColors.muted,
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        for (final d in days)
          Expanded(
            child: Text(_weekdays[d.day.weekday - 1],
                textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: AppColors.muted)),
          ),
      ]),
      const SizedBox(height: 10),
      Wrap(spacing: 14, runSpacing: 6, children: [
        LegendDot(colors[0], 'Received'),
        LegendDot(colors[1], 'Sent'),
        LegendDot(colors[2], 'Your requests'),
      ]),
    ]);
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({required this.groups, required this.colors, required this.grid, required this.label});
  final List<List<int>> groups;
  final List<Color> colors;
  final Color grid, label;

  @override
  void paint(Canvas canvas, Size size) {
    final top = groups.expand((g) => g).fold<int>(0, math.max);
    final maxV = top <= 0 ? 1 : _nice(top);
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    const lines = 4;
    for (var i = 0; i <= lines; i++) {
      final y = size.height - size.height * i / lines;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint..color = grid.withValues(alpha: i == 0 ? 1 : 0.45));
      if (i > 0) {
        final tp = TextPainter(
          text: TextSpan(text: '${(maxV * i / lines).round()}', style: TextStyle(fontSize: 9.5, color: label)),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, Offset(0, y - tp.height - 1));
      }
    }
    if (groups.isEmpty) return;
    final slot = size.width / groups.length;
    final barW = math.min(10.0, (slot * 0.7) / colors.length);
    final groupW = barW * colors.length + 2 * (colors.length - 1);
    for (var gi = 0; gi < groups.length; gi++) {
      final x0 = slot * gi + (slot - groupW) / 2;
      for (var bi = 0; bi < groups[gi].length; bi++) {
        final v = groups[gi][bi];
        final h = v <= 0 ? 2.0 : size.height * v / maxV;
        final r = RRect.fromRectAndCorners(
          Rect.fromLTWH(x0 + bi * (barW + 2), size.height - h, barW, h),
          topLeft: const Radius.circular(4),
          topRight: const Radius.circular(4),
        );
        canvas.drawRRect(r, Paint()..color = v <= 0 ? colors[bi].withValues(alpha: 0.25) : colors[bi]);
      }
    }
  }

  static int _nice(int v) {
    for (final step in [4, 8, 12, 20, 40, 60, 100, 200, 400, 1000]) {
      if (v <= step) return step;
    }
    return ((v / 1000).ceil()) * 1000;
  }

  @override
  bool shouldRepaint(_BarsPainter old) => old.groups != groups || old.colors != colors;
}

/// A ring split into coloured parts, with something in the middle.
class DonutChart extends StatelessWidget {
  const DonutChart({super.key, required this.parts, this.size = 128, this.center, this.thickness = 16});
  final List<(String, int, Color)> parts;
  final double size, thickness;
  final Widget? center;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _DonutPainter(parts: parts, thickness: thickness, track: AppColors.surface2),
          child: Center(child: center),
        ),
      );
}

class _DonutPainter extends CustomPainter {
  _DonutPainter({required this.parts, required this.thickness, required this.track});
  final List<(String, int, Color)> parts;
  final double thickness;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(thickness / 2, thickness / 2, size.width - thickness, size.height - thickness);
    final base = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = thickness
      ..color = track;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    final total = parts.fold<int>(0, (a, p) => a + p.$2);
    if (total <= 0) return;
    const gap = 0.05;
    var start = -math.pi / 2;
    for (final (_, value, color) in parts) {
      if (value <= 0) continue;
      final sweep = math.pi * 2 * value / total;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = thickness
        ..strokeCap = StrokeCap.round
        ..color = color;
      final visible = parts.where((p) => p.$2 > 0).length > 1 ? math.max(0.01, sweep - gap) : sweep;
      canvas.drawArc(rect, start + (sweep - visible) / 2, visible, false, paint);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(_DonutPainter old) => old.parts != parts;
}

/// Ranked horizontal bars: "Hesam Jafari ███████ 9".
class RankBars extends StatelessWidget {
  const RankBars({super.key, required this.items, this.colors, this.labelOf});
  final List<NameCount> items;
  final List<Color>? colors;
  final String Function(String)? labelOf;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text('Nothing yet', style: TextStyle(color: AppColors.muted)),
      );
    }
    final top = items.map((i) => i.count).fold<int>(1, math.max);
    final palette = colors ?? AppColors.current.chart;
    return Column(children: [
      for (var i = 0; i < items.length; i++)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(children: [
            SizedBox(
              width: 108,
              child: Text(labelOf?.call(items[i].name) ?? items[i].name,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: AppColors.text)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: LayoutBuilder(
                builder: (_, c) => Stack(children: [
                  Container(height: 10, decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(6))),
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 500),
                    curve: Curves.easeOutCubic,
                    height: 10,
                    width: math.max(6, c.maxWidth * items[i].count / top),
                    decoration: BoxDecoration(color: palette[i % palette.length], borderRadius: BorderRadius.circular(6)),
                  ),
                ]),
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 28,
              child: Text('${items[i].count}', textAlign: TextAlign.right, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
            ),
          ]),
        ),
    ]);
  }
}

/// Busiest hours: one column per hour of the day (0-23), the busiest highlighted.
class HoursChart extends StatelessWidget {
  const HoursChart({super.key, required this.hours, this.height = 110});
  final List<int> hours;
  final double height;

  @override
  Widget build(BuildContext context) {
    final top = hours.fold<int>(0, math.max);
    final busiest = top > 0 ? hours.indexOf(top) : -1;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: height,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var h = 0; h < hours.length; h++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.2),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 500),
                  curve: Curves.easeOutCubic,
                  height: top == 0 ? 3 : math.max(3, height * hours[h] / top),
                  decoration: BoxDecoration(
                    color: h == busiest ? AppColors.accent : AppColors.accent.withValues(alpha: hours[h] == 0 ? 0.15 : 0.45),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      Row(children: [
        for (final label in ['0', '6', '12', '18', '23'])
          Expanded(
            child: Text(label, textAlign: label == '0' ? TextAlign.left : label == '23' ? TextAlign.right : TextAlign.center,
                style: TextStyle(fontSize: 11, color: AppColors.muted)),
          ),
      ]),
      if (busiest >= 0) ...[
        const SizedBox(height: 8),
        Text('Busiest around ${busiest.toString().padLeft(2, '0')}:00', style: TextStyle(fontSize: 12.5, color: AppColors.accent)),
      ],
    ]);
  }
}
