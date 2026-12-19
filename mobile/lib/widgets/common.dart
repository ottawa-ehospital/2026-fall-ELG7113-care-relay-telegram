import 'package:flutter/material.dart';

import '../theme.dart';

/// Where a piece of information comes from. Shown next to data everywhere in the app.
enum Source { device, record, ai, surgeonA, surgeonB, telegram, simulated }

class SourceBadge extends StatelessWidget {
  const SourceBadge(this.source, {super.key, this.label});
  final Source source;
  final String? label;

  static (String, Color, IconData) style(Source s) => switch (s) {
        Source.device => ('DEVICE', AppColors.srcDevice, Icons.sensors),
        Source.record => ('RECORD', AppColors.srcRecord, Icons.description_outlined),
        Source.ai => ('AI AGENT', AppColors.srcAi, Icons.auto_awesome),
        Source.surgeonA => ('SURGEON', AppColors.srcSurgeonA, Icons.person_outline),
        Source.surgeonB => ('SPECIALIST', AppColors.srcSurgeonB, Icons.person_pin_outlined),
        Source.telegram => ('TELEGRAM · LIVE', AppColors.spo2, Icons.send),
        Source.simulated => ('SIMULATED', AppColors.srcSimulated, Icons.science_outlined),
      };

  @override
  Widget build(BuildContext context) {
    final (text, color, icon) = style(source);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        border: Border.all(color: color.withValues(alpha: 0.55)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 11, color: color),
        const SizedBox(width: 4),
        Text(label ?? text, style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w700, letterSpacing: 0.6)),
      ]),
    );
  }
}

/// A titled card used for every section.
class Panel extends StatelessWidget {
  const Panel({super.key, required this.title, required this.child, this.icon, this.trailing, this.padding = const EdgeInsets.all(16)});
  final String title;
  final IconData? icon;
  final Widget? trailing;
  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: AppColors.surface, border: Border.all(color: AppColors.border), borderRadius: BorderRadius.circular(14)),
      padding: padding,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          if (icon != null) ...[Icon(icon, size: 18, color: AppColors.muted), const SizedBox(width: 8)],
          Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
          if (trailing != null) trailing!,
        ]),
        const SizedBox(height: 12),
        child,
      ]),
    );
  }
}

class StatusDot extends StatelessWidget {
  const StatusDot(this.color, {super.key, this.size = 9});
  final Color color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle, boxShadow: [BoxShadow(color: color.withValues(alpha: 0.6), blurRadius: 6)]),
      );
}

/// Small pill showing whether a service is real or simulated.
class ServiceChip extends StatelessWidget {
  const ServiceChip({super.key, required this.label, required this.live});
  final String label;
  final bool live;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(20), border: Border.all(color: AppColors.border)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          StatusDot(live ? AppColors.ok : AppColors.srcSimulated, size: 7),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 12, color: AppColors.muted)),
        ]),
      );
}

String hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Asks yes / no. True when the user confirms.
Future<bool> confirm(BuildContext context, String title, String body, {String yes = 'Continue'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(yes)),
        ],
      ),
    ) ??
    false;

/// A round avatar with initials, coloured from the name (the same name always gets the same colour).
class Avatar extends StatelessWidget {
  const Avatar(this.name, {super.key, this.size = 44, this.icon});
  final String name;
  final double size;
  final IconData? icon;

  static Color colorFor(String name) {
    final colors = AppColors.current.chart;
    return colors[name.codeUnits.fold<int>(0, (a, c) => a + c) % colors.length];
  }

  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final initials = words.isEmpty ? '?' : (words.first.characters.first + (words.length > 1 ? words[1].characters.first : '')).toUpperCase();
    final c = colorFor(name);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(shape: BoxShape.circle, color: c.withValues(alpha: 0.18), border: Border.all(color: c.withValues(alpha: 0.5))),
      child: icon != null
          ? Icon(icon, size: size * 0.45, color: c)
          : Text(initials, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: size * 0.36)),
    );
  }
}

/// "09:41" today, "Mon" this week, "24 Nov" otherwise.
String shortWhen(DateTime? t) {
  if (t == null) return '';
  final now = DateTime.now();
  if (t.year == now.year && t.month == now.month && t.day == now.day) return hm(t);
  if (now.difference(t).inDays < 6) return const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1];
  return '${t.day} ${const ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'][t.month - 1]}';
}

/// A section title in lists ("TODAY", "YOUR LANGUAGES").
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Text(text.toUpperCase(), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, letterSpacing: 0.8, color: AppColors.muted)),
      );
}

/// A big title with a line under it, used at the top of every tab.
class TabHeader extends StatelessWidget {
  const TabHeader({super.key, required this.title, this.subtitle, this.trailing});
  final String title;
  final String? subtitle;
  final Widget? trailing;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: AppColors.text)),
              if (subtitle != null) Text(subtitle!, style: TextStyle(fontSize: 13, color: AppColors.muted)),
            ]),
          ),
          if (trailing != null) trailing!,
        ]),
      );
}

/// Two columns of equal-height cells that grow with their content (unlike a fixed-ratio grid, which overflows with
/// large text sizes).
class TwoColumns extends StatelessWidget {
  const TwoColumns({super.key, required this.children, this.spacing = 10});
  final List<Widget> children;
  final double spacing;
  @override
  Widget build(BuildContext context) => Column(children: [
        for (var i = 0; i < children.length; i += 2)
          Padding(
            padding: EdgeInsets.only(bottom: i + 2 < children.length ? spacing : 0),
            child: IntrinsicHeight(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Expanded(child: children[i]),
                SizedBox(width: spacing),
                Expanded(child: i + 1 < children.length ? children[i + 1] : const SizedBox()),
              ]),
            ),
          ),
      ]);
}

/// Runs an action and shows any error as a snack bar.
Future<void> runAction(BuildContext context, Future<void> Function() action, {String? done}) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
    if (done != null) messenger.showSnackBar(SnackBar(content: Text(done)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppColors.alarm, duration: const Duration(seconds: 6)));
  }
}
