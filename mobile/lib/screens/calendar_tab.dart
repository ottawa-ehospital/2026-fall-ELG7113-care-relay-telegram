import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/calendar_logic.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/schedule_sheet.dart';

/// A calendar of what is scheduled, like Outlook or Apple Calendar: Day and Week views with one row per hour, and a
/// Month view. Tap an empty hour to schedule something there (a message to someone, a reminder, or a request to the
/// assistant); tap a block to see it, send it now or cancel it. Scheduled messages are sent by the backend at their
/// time, even when the app is closed.
class CalendarTab extends StatefulWidget {
  const CalendarTab({super.key});
  @override
  State<CalendarTab> createState() => CalendarTabState();
}

enum CalView { day, week, month }

class CalendarTabState extends State<CalendarTab> {
  CalView view = CalView.day;
  DateTime day = dayOf(DateTime.now()); // the selected day (anchors week and month too)
  List<ScheduledItem> _upcoming = [], _history = [];
  bool _loading = false;
  String? _error;
  int _seenTab = -1;
  Timer? _clock; // moves the "now" line

  static const tabIndex = 2;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  Future<void> load() async {
    final api = context.read<AppState>().api;
    if (api == null || _loading) return;
    setState(() => _loading = true);
    try {
      final (up, hist) = await api.schedule();
      if (mounted) {
        setState(() {
          _upcoming = up;
          _history = hist;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _new(DateTime at) async {
    final s = context.read<AppState>();
    if (s.chats == null && s.status?.telegramConnected == true) unawaited(s.loadChats(quiet: true)); // names to pick from
    final item = await showScheduleSheet(context, at: at);
    if (item != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Scheduled for ${longDay(item.runAt)} at ${hhmm(item.runAt)}')));
      await load();
    }
  }

  void _move(int dir) => setState(() {
        day = switch (view) {
          CalView.day => DateTime(day.year, day.month, day.day + dir),
          CalView.week => DateTime(day.year, day.month, day.day + 7 * dir),
          CalView.month => DateTime(day.year, day.month + dir, 1),
        };
      });

  String get _title {
    switch (view) {
      case CalView.day:
        return '${monthLong[day.month - 1]} ${day.year}';
      case CalView.week:
        final a = weekStart(day), b = a.add(const Duration(days: 6));
        return a.month == b.month ? '${monthLong[a.month - 1]} ${a.year}' : '${monthShort[a.month - 1]} – ${monthShort[b.month - 1]} ${b.year}';
      case CalView.month:
        return '${monthLong[day.month - 1]} ${day.year}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final tab = context.select<AppState, int>((s) => s.tab);
    if (tab == tabIndex && _seenTab != tabIndex) WidgetsBinding.instance.addPostFrameCallback((_) => load());
    _seenTab = tab;
    final today = dayOf(DateTime.now());
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
        child: Row(children: [
          Expanded(child: Text(_title, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.text))),
          if (!sameDay(day, today) || view == CalView.month)
            TextButton(onPressed: () => setState(() => day = today), child: const Text('Today')),
          IconButton(tooltip: 'Previous', onPressed: () => _move(-1), icon: const Icon(Icons.chevron_left)),
          IconButton(tooltip: 'Next', onPressed: () => _move(1), icon: const Icon(Icons.chevron_right)),
          IconButton.filled(
            tooltip: 'New',
            onPressed: () {
              final now = DateTime.now();
              _new(sameDay(day, today) ? DateTime(now.year, now.month, now.day, now.hour + 1) : DateTime(day.year, day.month, day.day, 9));
            },
            icon: const Icon(Icons.add),
          ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<CalView>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: CalView.day, label: Text('Day')),
              ButtonSegment(value: CalView.week, label: Text('Week')),
              ButtonSegment(value: CalView.month, label: Text('Month')),
            ],
            selected: {view},
            onSelectionChanged: (v) => setState(() => view = v.first),
          ),
        ),
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(children: [
            Icon(Icons.cloud_off_outlined, size: 16, color: AppColors.alarm),
            const SizedBox(width: 8),
            Expanded(child: Text(_error!, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppColors.muted))),
            TextButton(onPressed: load, child: const Text('Retry')),
          ]),
        ),
      Expanded(child: _body()),
    ]);
  }

  Widget _body() {
    switch (view) {
      case CalView.day:
        final start = weekStart(day);
        final weekEvents = occurrences(_upcoming, _history, start, start.add(const Duration(days: 7)));
        return Column(children: [
          _WeekStrip(
            selected: day,
            events: weekEvents,
            onPick: (d) => setState(() => day = d),
            onSwipe: (dir) => setState(() => day = DateTime(day.year, day.month, day.day + 7 * dir)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 6),
            child: Row(children: [
              Expanded(
                child: Text(longDay(day),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, color: AppColors.text)),
              ),
              const SizedBox(width: 8),
              Text(_countText(weekEvents.where((e) => sameDay(e.at, day)).length), style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
            ]),
          ),
          Divider(height: 1, color: AppColors.border),
          Expanded(
            child: TimeGrid(
              key: ValueKey('day-${day.toIso8601String()}'),
              days: [day],
              events: weekEvents.where((e) => sameDay(e.at, day)).toList(),
              onTapSlot: _new,
              onTapEvent: _details,
            ),
          ),
        ]);
      case CalView.week:
        final start = weekStart(day);
        final days = [for (var i = 0; i < 7; i++) DateTime(start.year, start.month, start.day + i)];
        return Column(children: [
          _WeekHeader(days: days, onPick: _openDay),
          Divider(height: 1, color: AppColors.border),
          Expanded(
            child: TimeGrid(
              key: ValueKey('week-${start.toIso8601String()}'),
              days: days,
              events: occurrences(_upcoming, _history, start, start.add(const Duration(days: 7))),
              onTapSlot: _new,
              onTapEvent: _details,
            ),
          ),
        ]);
      case CalView.month:
        final grid = monthGrid(day);
        return _MonthView(
          month: day,
          grid: grid,
          events: occurrences(_upcoming, _history, grid.first, grid.last.add(const Duration(days: 1))),
          onPick: _openDay,
        );
    }
  }

  /// A day picked in the week header or the month: show it in the Day view.
  void _openDay(DateTime d) => setState(() {
        day = d;
        view = CalView.day;
      });

  static String _countText(int n) => n == 0 ? 'Nothing scheduled' : n == 1 ? '1 item' : '$n items';

  Future<void> _details(CalEvent e) async {
    final s = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (_) => _EventDetails(event: e),
    );
    if (action == null || !mounted) return;
    try {
      if (action == 'cancel') {
        final ok = await confirm(context, e.item.repeats ? 'Cancel every time?' : 'Cancel this?',
            e.item.repeats ? 'This repeats ${e.item.repeatName.toLowerCase()}: all the coming times are cancelled.' : e.item.text,
            yes: 'Cancel it');
        if (!ok) return;
        await s.api!.cancelSchedule(e.item.id);
        messenger.showSnackBar(const SnackBar(content: Text('Cancelled')));
      } else if (action == 'run') {
        final done = await s.api!.runScheduleNow(e.item.id);
        messenger.showSnackBar(SnackBar(content: Text(done.lastResult ?? 'Done')));
      }
      await load();
    } catch (err) {
      messenger.showSnackBar(SnackBar(content: Text('$err'), backgroundColor: AppColors.alarm));
    }
  }
}

/// Colour and icon of a scheduled item.
(Color, IconData) styleOf(ScheduledItem item) => switch (item.kind) {
      'reminder' => (AppColors.warn, Icons.alarm),
      'agent' => (AppColors.srcAi, Icons.auto_awesome),
      _ => (AppColors.accent, item.format == 'text' ? Icons.send : Icons.graphic_eq),
    };

// ------------------------------------------------------------------ the hour grid (day and week)

/// Rows of one hour (00:00 to 23:00), one column per day. Tap an empty slot to schedule there.
class TimeGrid extends StatefulWidget {
  const TimeGrid({super.key, required this.days, required this.events, required this.onTapSlot, required this.onTapEvent});
  final List<DateTime> days;
  final List<CalEvent> events;
  final ValueChanged<DateTime> onTapSlot;
  final ValueChanged<CalEvent> onTapEvent;

  static const hourHeight = 60.0, gutter = 52.0;

  @override
  State<TimeGrid> createState() => _TimeGridState();
}

class _TimeGridState extends State<TimeGrid> {
  late final ScrollController _scroll;

  @override
  void initState() {
    super.initState();
    // open at the current hour (today) or at 08:00, with an hour above it
    final now = DateTime.now();
    final first = widget.days.any((d) => sameDay(d, now)) ? math.max(0, now.hour - 1) : 7;
    _scroll = ScrollController(initialScrollOffset: first * TimeGrid.hourHeight);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const hh = TimeGrid.hourHeight;
    final now = DateTime.now();
    return SingleChildScrollView(
      controller: _scroll,
      child: SizedBox(
        height: 24 * hh + 12,
        child: LayoutBuilder(builder: (context, c) {
          final colW = (c.maxWidth - TimeGrid.gutter) / widget.days.length;
          final children = <Widget>[];
          // hour lines and labels
          for (var h = 0; h < 24; h++) {
            children.add(Positioned(
              top: h * hh,
              left: 0,
              right: 0,
              child: Row(children: [
                SizedBox(
                  width: TimeGrid.gutter,
                  child: Transform.translate(
                    offset: const Offset(0, -7),
                    child: Text(h == 0 ? '' : '${h.toString().padLeft(2, '0')}:00',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: AppColors.muted)),
                  ),
                ),
                Expanded(child: Container(height: 1, color: AppColors.border.withValues(alpha: 0.7))),
              ]),
            ));
          }
          // day separators (week view)
          for (var i = 1; i < widget.days.length; i++) {
            children.add(Positioned(
              top: 0,
              bottom: 0,
              left: TimeGrid.gutter + i * colW,
              child: Container(width: 1, color: AppColors.border.withValues(alpha: 0.5)),
            ));
          }
          // tapping an empty slot (below the events, so a tap on an event goes to the event)
          children.add(Positioned.fill(
            left: TimeGrid.gutter,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                final col = (d.localPosition.dx / colW).floor().clamp(0, widget.days.length - 1);
                final hour = (d.localPosition.dy / hh).floor().clamp(0, 23);
                final dd = widget.days[col];
                widget.onTapSlot(DateTime(dd.year, dd.month, dd.day, hour));
              },
            ),
          ));
          // the events: side by side when they share an hour
          for (var col = 0; col < widget.days.length; col++) {
            final mine = widget.events.where((e) => sameDay(e.at, widget.days[col])).toList();
            final byHour = <int, List<CalEvent>>{};
            for (final e in mine) {
              byHour.putIfAbsent(e.at.hour, () => []).add(e);
            }
            for (final group in byHour.values) {
              for (var i = 0; i < group.length; i++) {
                final e = group[i];
                final w = (colW - 4) / group.length;
                children.add(Positioned(
                  top: (e.at.hour + e.at.minute / 60) * hh + 1,
                  left: TimeGrid.gutter + col * colW + 2 + i * w,
                  width: w - 2,
                  height: hh - 4,
                  child: _EventBlock(event: e, compact: widget.days.length > 1, onTap: () => widget.onTapEvent(e)),
                ));
              }
            }
          }
          // now
          final todayCol = widget.days.indexWhere((d) => sameDay(d, now));
          if (todayCol >= 0) {
            final y = (now.hour + now.minute / 60) * hh;
            children.add(Positioned(
              top: y - 4,
              left: TimeGrid.gutter + todayCol * colW - 4,
              width: colW + 4,
              child: IgnorePointer(
                child: Row(children: [
                  Container(width: 9, height: 9, decoration: BoxDecoration(color: AppColors.alarm, shape: BoxShape.circle)),
                  Expanded(child: Container(height: 2, color: AppColors.alarm)),
                ]),
              ),
            ));
          }
          return Stack(clipBehavior: Clip.none, children: children);
        }),
      ),
    );
  }
}

class _EventBlock extends StatelessWidget {
  const _EventBlock({required this.event, required this.compact, required this.onTap});
  final CalEvent event;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final item = event.item;
    final (color, icon) = styleOf(item);
    final failed = item.status == 'failed';
    return Opacity(
      opacity: event.past ? 0.55 : 1,
      child: Material(
        color: color.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: failed ? AppColors.alarm : color.withValues(alpha: 0.55)),
            ),
            padding: EdgeInsets.symmetric(horizontal: compact ? 3 : 8, vertical: 4),
            child: compact
                ? Center(child: Icon(event.past ? (failed ? Icons.error_outline : Icons.check) : icon, size: 16, color: color))
                : Row(children: [
                    Container(width: 3, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
                        Row(children: [
                          Icon(icon, size: 14, color: color),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(item.title,
                                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: AppColors.text)),
                          ),
                          const SizedBox(width: 6),
                          Text(hhmm(event.at), style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
                          if (item.repeats) ...[const SizedBox(width: 4), Icon(Icons.repeat, size: 12, color: AppColors.muted)],
                          if (event.past) ...[
                            const SizedBox(width: 4),
                            Icon(failed ? Icons.error_outline : Icons.check_circle, size: 13, color: failed ? AppColors.alarm : AppColors.ok),
                          ],
                        ]),
                        Text(item.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
                      ]),
                    ),
                  ]),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ week strip (day view) and week header

class _WeekStrip extends StatelessWidget {
  const _WeekStrip({required this.selected, required this.events, required this.onPick, required this.onSwipe});
  final DateTime selected;
  final List<CalEvent> events;
  final ValueChanged<DateTime> onPick;
  final ValueChanged<int> onSwipe;

  @override
  Widget build(BuildContext context) {
    final start = weekStart(selected);
    final today = DateTime.now();
    return GestureDetector(
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v.abs() > 200) onSwipe(v < 0 ? 1 : -1);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(children: [
          for (var i = 0; i < 7; i++)
            Expanded(child: Builder(builder: (_) {
              final d = DateTime(start.year, start.month, start.day + i);
              final isSel = sameDay(d, selected), isToday = sameDay(d, today);
              final kinds = events.where((e) => sameDay(e.at, d)).map((e) => styleOf(e.item).$1).toSet().take(3);
              return InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => onPick(d),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(children: [
                    Text(weekdayShort[i].substring(0, 1), style: TextStyle(fontSize: 12, color: AppColors.muted)),
                    const SizedBox(height: 4),
                    Container(
                      width: 36,
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: isSel ? (isToday ? AppColors.alarm : AppColors.accent) : Colors.transparent,
                      ),
                      child: Text('${d.day}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: isSel ? Colors.white : (isToday ? AppColors.alarm : AppColors.text),
                          )),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 6,
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        for (final c in kinds)
                          Container(width: 5, height: 5, margin: const EdgeInsets.symmetric(horizontal: 1), decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                      ]),
                    ),
                  ]),
                ),
              );
            })),
        ]),
      ),
    );
  }
}

class _WeekHeader extends StatelessWidget {
  const _WeekHeader({required this.days, required this.onPick});
  final List<DateTime> days;
  final ValueChanged<DateTime> onPick;
  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    return Row(children: [
      const SizedBox(width: TimeGrid.gutter),
      for (final d in days)
        Expanded(
          child: InkWell(
            onTap: () => onPick(d),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(children: [
                Text(weekdayShort[d.weekday - 1].substring(0, 1), style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
                const SizedBox(height: 2),
                Container(
                  width: 28,
                  height: 28,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: sameDay(d, today) ? AppColors.alarm : Colors.transparent),
                  child: Text('${d.day}',
                      style: TextStyle(fontWeight: FontWeight.w700, color: sameDay(d, today) ? Colors.white : AppColors.text)),
                ),
              ]),
            ),
          ),
        ),
    ]);
  }
}

// ------------------------------------------------------------------ month

class _MonthView extends StatelessWidget {
  const _MonthView({required this.month, required this.grid, required this.events, required this.onPick});
  final DateTime month;
  final List<DateTime> grid;
  final List<CalEvent> events;
  final ValueChanged<DateTime> onPick;

  @override
  Widget build(BuildContext context) {
    final today = DateTime.now();
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Column(children: [
        Row(children: [
          for (final w in weekdayShort)
            Expanded(child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(w, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: AppColors.muted)),
            )),
        ]),
        Expanded(
          child: Column(children: [
            for (var week = 0; week < 6; week++)
              Expanded(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(child: Builder(builder: (_) {
                      final d = grid[week * 7 + i];
                      final inMonth = d.month == month.month;
                      final mine = events.where((e) => sameDay(e.at, d)).toList();
                      final isToday = sameDay(d, today);
                      return InkWell(
                        onTap: () => onPick(d),
                        child: Container(
                          margin: const EdgeInsets.all(1.5),
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: inMonth ? AppColors.surface : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: isToday ? AppColors.alarm : AppColors.border.withValues(alpha: inMonth ? 0.8 : 0.3)),
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${d.day}',
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12.5,
                                  color: isToday ? AppColors.alarm : (inMonth ? AppColors.text : AppColors.muted.withValues(alpha: 0.5)),
                                )),
                            const SizedBox(height: 2),
                            for (final e in mine.take(2))
                              Container(
                                margin: const EdgeInsets.only(top: 2),
                                height: 5,
                                decoration: BoxDecoration(
                                  color: styleOf(e.item).$1.withValues(alpha: e.past ? 0.4 : 1),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                            if (mine.length > 2)
                              Text('+${mine.length - 2}', style: TextStyle(fontSize: 9.5, color: AppColors.muted)),
                          ]),
                        ),
                      );
                    })),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }
}

// ------------------------------------------------------------------ details

class _EventDetails extends StatelessWidget {
  const _EventDetails({required this.event});
  final CalEvent event;

  @override
  Widget build(BuildContext context) {
    final item = event.item;
    final (color, icon) = styleOf(item);
    final status = switch (item.status) {
      'done' => ('Done', AppColors.ok),
      'failed' => ('Could not be done', AppColors.alarm),
      'running' => ('Running now', AppColors.accent),
      _ => ('Scheduled', color),
    };
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(item.title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AppColors.text)),
                Text(switch (item.kind) { 'reminder' => 'Reminder', 'agent' => 'Request to the assistant', _ => item.format == 'text' ? 'Telegram message' : 'Telegram voice note' },
                    style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              ]),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: status.$2.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(10)),
              child: Text(status.$1, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: status.$2)),
            ),
          ]),
          const SizedBox(height: 16),
          _row(Icons.event, '${longDay(event.at)} · ${hhmm(event.at)}'),
          _row(Icons.repeat, item.repeatName),
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(12)),
            child: SelectableText(item.text, style: TextStyle(fontSize: 15, height: 1.4, color: AppColors.text)),
          ),
          if (item.lastResult != null) ...[
            const SizedBox(height: 8),
            Text('Last time: ${item.lastResult}', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
          ],
          if (item.status == 'pending' && !event.past) ...[
            const SizedBox(height: 16),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => Navigator.pop(context, 'cancel'),
                  icon: Icon(Icons.delete_outline, color: AppColors.alarm),
                  label: Text('Cancel', style: TextStyle(color: AppColors.alarm)),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => Navigator.pop(context, 'run'),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(item.isMessage ? 'Send now' : 'Do it now'),
                ),
              ),
            ]),
          ],
        ]),
      ),
    );
  }

  Widget _row(IconData icon, String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(icon, size: 18, color: AppColors.muted),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(color: AppColors.text))),
        ]),
      );
}
