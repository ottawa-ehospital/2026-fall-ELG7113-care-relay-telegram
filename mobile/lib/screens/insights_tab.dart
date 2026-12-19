import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/charts.dart';
import '../widgets/common.dart';

/// Charts of your own activity: messages per day and per hour, who you talk to most, how you ask (voice or text, and
/// in which language) and what the assistant did for you.
class InsightsTab extends StatefulWidget {
  const InsightsTab({super.key});
  @override
  State<InsightsTab> createState() => _InsightsTabState();
}

class _InsightsTabState extends State<InsightsTab> {
  int _days = 7;
  Stats? _stats;
  String? _error;
  bool _loading = false;
  int _seenTab = -1;

  Future<void> _load() async {
    final s = context.read<AppState>();
    if (s.api == null || _loading) return;
    setState(() => _loading = true);
    try {
      final st = await s.api!.stats(days: _days);
      if (mounted) {
        setState(() {
          _stats = st;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static const _toolNames = {'telegram': 'Telegram', 'memory': 'Notes'};

  @override
  Widget build(BuildContext context) {
    final tab = context.select<AppState, int>((s) => s.tab);
    if (tab == 3 && _seenTab != 3) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load()); // fresh numbers each time the tab is opened
    }
    _seenTab = tab;
    final st = _stats;
    return Column(children: [
      TabHeader(
        title: 'Insights',
        subtitle: 'Your last $_days days',
        trailing: IconButton(
          tooltip: 'Refresh',
          onPressed: _load,
          icon: _loading ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 7, label: Text('7 days')),
              ButtonSegment(value: 14, label: Text('14 days')),
              ButtonSegment(value: 30, label: Text('30 days')),
            ],
            selected: {_days},
            onSelectionChanged: (v) {
              setState(() => _days = v.first);
              _load();
            },
          ),
        ),
      ),
      Expanded(
        child: st == null
            ? (_error != null
                ? Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted))))
                : const Center(child: CircularProgressIndicator()))
            : RefreshIndicator(onRefresh: _load, child: _charts(st)),
      ),
    ]);
  }

  Widget _charts(Stats st) {
    final p = AppColors.current;
    final telegram = st.sent + st.received;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      TwoColumns(
        children: [
          StatTile(icon: Icons.call_received, label: 'Messages received', value: '${st.received}', color: p.incoming,
              hint: st.voiceReceived > 0 ? '${st.voiceReceived} voice' : null),
          StatTile(icon: Icons.call_made, label: 'Messages sent', value: '${st.sent}', color: p.outgoing),
          StatTile(icon: Icons.mic_none, label: 'Requests to the assistant', value: '${st.requests}', color: p.me,
              hint: st.requests > 0 ? '${(100 * st.voiceRequests / st.requests).round()}% by voice' : null),
          StatTile(icon: Icons.bookmark_outline, label: 'Saved notes', value: '${st.memories}', color: p.ai, hint: '${st.contacts} contacts'),
        ],
      ),
      _Card(
        title: 'Activity per day',
        icon: Icons.bar_chart_rounded,
        note: st.days.length > 14 ? 'Grouped by week' : null,
        child: ActivityChart(days: st.days.length > 14 ? _weekly(st.days) : st.days),
      ),
      _Card(
        title: 'Busiest hours',
        icon: Icons.schedule,
        child: st.hours.every((h) => h == 0) ? _empty() : HoursChart(hours: st.hours),
      ),
      _Card(
        title: 'Sent and received',
        icon: Icons.donut_large,
        child: telegram == 0
            ? _empty()
            : _DonutWithLegend(parts: [('Received', st.received, p.incoming), ('Sent', st.sent, p.outgoing)], centerLabel: 'messages'),
      ),
      _Card(
        title: 'How you ask',
        icon: Icons.record_voice_over_outlined,
        child: st.requests == 0
            ? _empty()
            : _DonutWithLegend(parts: [('By voice', st.voiceRequests, p.me), ('Typed', st.textRequests, p.ai)], centerLabel: 'requests'),
      ),
      _Card(
        title: 'Languages you speak',
        icon: Icons.translate,
        child: st.languages.isEmpty
            ? _empty('Send a voice message to see this')
            : _DonutWithLegend(
                parts: [
                  for (var i = 0; i < st.languages.length; i++)
                    (languageNames[st.languages[i].name] ?? st.languages[i].name.toUpperCase(), st.languages[i].count, p.chart[i % p.chart.length])
                ],
                centerLabel: 'voice',
              ),
      ),
      _Card(title: 'Who you talk with most', icon: Icons.people_alt_outlined, child: RankBars(items: st.topPeople)),
      _Card(
        title: 'What the assistant used',
        icon: Icons.handyman_outlined,
        child: RankBars(items: st.tools, labelOf: (n) => _toolNames[n] ?? n, colors: [p.accent2, p.ai, p.accent]),
      ),
    ]);
  }

  /// More than two weeks: one bar group per week, so the bars stay readable.
  static List<DayCount> _weekly(List<DayCount> days) {
    final out = <DayCount>[];
    for (var i = 0; i < days.length; i += 7) {
      final week = days.sublist(i, i + 7 > days.length ? days.length : i + 7);
      out.add(DayCount.fromJson({
        'day': week.last.day.toIso8601String().substring(0, 10),
        'sent': week.fold<int>(0, (a, d) => a + d.sent),
        'received': week.fold<int>(0, (a, d) => a + d.received),
        'requests': week.fold<int>(0, (a, d) => a + d.requests),
      }));
    }
    return out;
  }

  Widget _empty([String text = 'Nothing yet in this period']) =>
      Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(text, style: TextStyle(color: AppColors.muted)));
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.icon, required this.child, this.note});
  final String title;
  final IconData icon;
  final Widget child;
  final String? note;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: AppColors.border)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 18, color: AppColors.muted),
            const SizedBox(width: 8),
            Expanded(child: Text(title, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.text))),
            if (note != null) Text(note!, style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      );
}

class _DonutWithLegend extends StatelessWidget {
  const _DonutWithLegend({required this.parts, required this.centerLabel});
  final List<(String, int, Color)> parts;
  final String centerLabel;
  @override
  Widget build(BuildContext context) {
    final total = parts.fold<int>(0, (a, p) => a + p.$2);
    return Row(children: [
      DonutChart(
        parts: parts,
        size: 118,
        center: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('$total', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.text)),
          Text(centerLabel, style: TextStyle(fontSize: 11, color: AppColors.muted)),
        ]),
      ),
      const SizedBox(width: 20),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final (label, value, color) in parts)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3))),
                const SizedBox(width: 8),
                Expanded(child: Text(label, style: TextStyle(fontSize: 13.5, color: AppColors.text))),
                Text('$value', style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.text)),
                SizedBox(
                  width: 44,
                  child: Text(total == 0 ? '' : '${(100 * value / total).round()}%',
                      textAlign: TextAlign.right, style: TextStyle(fontSize: 12, color: AppColors.muted)),
                ),
              ]),
            ),
        ]),
      ),
    ]);
  }
}
