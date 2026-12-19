import '../models/models.dart';

/// Date arithmetic for the Calendar tab, in local time. No widgets here, so it can be tested on its own.

/// One appearance of a scheduled item on the calendar (a repeating item appears on every day it runs).
class CalEvent {
  const CalEvent(this.item, this.at, {this.past = false});
  final ScheduledItem item;
  final DateTime at; // local
  final bool past; // already ran (or failed): shown faded
}

DateTime dayOf(DateTime t) => DateTime(t.year, t.month, t.day);

bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Monday of the week [t] is in.
DateTime weekStart(DateTime t) => dayOf(t).subtract(Duration(days: t.weekday - 1));

/// The 42 days (6 weeks, Monday first) shown for the month of [t].
List<DateTime> monthGrid(DateTime t) {
  final first = weekStart(DateTime(t.year, t.month, 1));
  return [for (var i = 0; i < 42; i++) DateTime(first.year, first.month, first.day + i)];
}

/// The next time after [t] for [repeat] (null for a one-off), keeping the time of day.
DateTime? nextOccurrence(DateTime t, String repeat) {
  switch (repeat) {
    case 'daily':
      return DateTime(t.year, t.month, t.day + 1, t.hour, t.minute);
    case 'weekly':
      return DateTime(t.year, t.month, t.day + 7, t.hour, t.minute);
    case 'weekdays':
      var n = DateTime(t.year, t.month, t.day + 1, t.hour, t.minute);
      while (n.weekday > DateTime.friday) {
        n = DateTime(n.year, n.month, n.day + 1, n.hour, n.minute);
      }
      return n;
    case 'monthly':
      final y = t.month == 12 ? t.year + 1 : t.year, m = t.month == 12 ? 1 : t.month + 1;
      final last = DateTime(y, m + 1, 0).day; // the last day of that month
      return DateTime(y, m, t.day > last ? last : t.day, t.hour, t.minute);
    default:
      return null;
  }
}

/// Every appearance of the scheduled items between [from] (inclusive) and [to] (exclusive), soonest first.
/// Upcoming items appear at their next run and, if they repeat, at every later one in the range. Finished one-offs
/// appear (faded) when they ran; cancelled ones do not appear.
List<CalEvent> occurrences(List<ScheduledItem> upcoming, List<ScheduledItem> history, DateTime from, DateTime to) {
  final out = <CalEvent>[];
  for (final item in upcoming) {
    DateTime? t = item.runAt;
    var guard = 0;
    while (t != null && t.isBefore(to) && guard++ < 500) {
      if (!t.isBefore(from)) out.add(CalEvent(item, t));
      if (!item.repeats) break;
      t = nextOccurrence(t, item.repeat);
    }
  }
  for (final item in history) {
    if (item.status == 'cancelled') continue;
    final t = item.lastRunAt ?? item.runAt;
    if (!t.isBefore(from) && t.isBefore(to)) out.add(CalEvent(item, t, past: true));
  }
  out.sort((a, b) => a.at.compareTo(b.at));
  return out;
}

const weekdayShort = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const weekdayLong = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const monthLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const monthShort = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Saturday, 5 December".
String longDay(DateTime t) => '${weekdayLong[t.weekday - 1]}, ${t.day} ${monthLong[t.month - 1]}';

/// "09:00".
String hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
