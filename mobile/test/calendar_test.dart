// The Calendar tab: date logic (repeats, weeks, months) and the screen (hour grid, tap a slot to schedule, tap an
// item to cancel it, month view). The backend is the in-memory FakeApi.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:surgical_consult_assistant/models/models.dart';
import 'package:surgical_consult_assistant/screens/calendar_tab.dart';
import 'package:surgical_consult_assistant/screens/home_screen.dart';
import 'package:surgical_consult_assistant/services/app_state.dart';
import 'package:surgical_consult_assistant/services/calendar_logic.dart';
import 'package:surgical_consult_assistant/theme.dart';

import 'fake_api.dart';

ScheduledItem _item(String id, DateTime at, {String kind = 'message', String repeat = 'none', String status = 'pending', DateTime? ran}) =>
    ScheduledItem.fromJson({
      'id': id, 'kind': kind, 'text': 'Happy birthday!', 'run_at': at.toUtc().toIso8601String(), 'repeat': repeat, 'status': status,
      'recipient_name': 'Hesam Jafari', 'chat_id': '111', if (ran != null) 'last_run_at': ran.toUtc().toIso8601String(),
    });

void main() {
  group('calendar logic', () {
    test('repeats keep the time of day; weekdays skip the weekend; monthly keeps the end of the month', () {
      final fri = DateTime(2026, 11, 27, 8, 0); // a Friday
      expect(nextOccurrence(fri, 'daily'), DateTime(2026, 11, 28, 8, 0));
      expect(nextOccurrence(fri, 'weekdays'), DateTime(2026, 11, 30, 8, 0)); // Monday
      expect(nextOccurrence(fri, 'weekly'), DateTime(2026, 12, 4, 8, 0));
      expect(nextOccurrence(DateTime(2027, 1, 31, 9), 'monthly'), DateTime(2027, 2, 28, 9));
      expect(nextOccurrence(DateTime(2026, 12, 15, 9), 'monthly'), DateTime(2027, 1, 15, 9));
      expect(nextOccurrence(fri, 'none'), isNull);
    });

    test('weeks start on Monday; a month shows 6 full weeks', () {
      expect(weekStart(DateTime(2026, 12, 5, 15)), DateTime(2026, 11, 30)); // Saturday 5 Dec -> Monday 30 Nov
      final grid = monthGrid(DateTime(2026, 12, 5));
      expect(grid.length, 42);
      expect(grid.first, DateTime(2026, 11, 30));
      expect(grid.first.weekday, DateTime.monday);
    });

    test('repeating items appear on every day they run; finished ones once; cancelled ones never', () {
      final mon = DateTime(2026, 11, 30), next = DateTime(2026, 12, 7);
      final events = occurrences(
        [_item('w', DateTime(2026, 11, 30, 8), repeat: 'weekdays'), _item('o', DateTime(2026, 12, 5, 9))],
        [
          _item('d', DateTime(2026, 12, 1, 10), status: 'done', ran: DateTime(2026, 12, 1, 10)),
          _item('c', DateTime(2026, 12, 2, 10), status: 'cancelled'),
        ],
        mon,
        next,
      );
      expect(events.where((e) => e.item.id == 'w').map((e) => e.at.day), [30, 1, 2, 3, 4]); // Mon-Fri only
      expect(events.where((e) => e.item.id == 'o').single.at, DateTime(2026, 12, 5, 9));
      expect(events.where((e) => e.item.id == 'd').single.past, isTrue);
      expect(events.any((e) => e.item.id == 'c'), isFalse);
      expect(events.map((e) => e.at).toList(), [...events.map((e) => e.at)]..sort()); // soonest first
    });
  });

  group('Calendar tab', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() => AppColors.current = Palette.midnight);

    final tomorrow = dayOf(DateTime.now()).add(const Duration(days: 1));

    Future<(AppState, FakeApi)> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1170, 2532); // an iPhone screen
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final api = FakeApi()
        ..scheduled.add({
          'id': 'h1', 'kind': 'message', 'text': 'Happy birthday!', 'status': 'pending', 'repeat': 'none', 'format': 'text',
          'run_at': DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 10).toUtc().toIso8601String(),
          'chat_id': '111', 'recipient_name': 'Hesam Jafari',
        });
      final s = AppState()
        ..api = api
        ..status = AppStatus.fromJson({'llm_ready': true, 'telegram_connected': true, 'voice': true, 'voice_input': true});
      await tester.pumpWidget(ChangeNotifierProvider.value(
        value: s,
        child: MaterialApp(theme: buildTheme(), home: const HomeScreen()),
      ));
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Calendar')));
      await tester.pumpAndSettle();
      return (s, api);
    }

    testWidgets('hour rows; a scheduled message shows as a block on its day; tap it to cancel', (tester) async {
      final (_, api) = await open(tester);
      expect(find.text('Day'), findsOneWidget);
      expect(find.text('Week'), findsOneWidget);
      await tester.tap(find.byTooltip('Next')); // tomorrow
      await tester.pumpAndSettle();
      expect(find.text(longDay(tomorrow)), findsOneWidget);
      expect(find.text('12:00'), findsOneWidget); // an hour row
      expect(find.text('Hesam Jafari'), findsOneWidget);
      expect(find.text('Happy birthday!'), findsOneWidget);

      await tester.tap(find.text('Hesam Jafari'));
      await tester.pumpAndSettle();
      expect(find.text('Send now'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel it'));
      await tester.pumpAndSettle();
      expect(api.cancelled, ['h1']);
      expect(find.text('Hesam Jafari'), findsNothing);
    });

    testWidgets('tap an empty hour: the "New" sheet opens at that time and schedules there', (tester) async {
      final (_, api) = await open(tester);
      await tester.tap(find.byTooltip('Next')); // tomorrow: the grid opens at 07:00
      await tester.pumpAndSettle();
      final grid = tester.getTopLeft(find.byType(TimeGrid));
      final scrolled = tester.widget<SingleChildScrollView>(find.descendant(of: find.byType(TimeGrid), matching: find.byType(SingleChildScrollView)));
      final offset = scrolled.controller!.offset;
      await tester.tapAt(grid + Offset(TimeGrid.gutter + 120, 14 * TimeGrid.hourHeight - offset + 30)); // the 14:00 row
      await tester.pumpAndSettle();
      expect(find.text('New'), findsOneWidget);
      expect(find.text('14:00'), findsWidgets); // the time pill (and the 14:00 row label behind the sheet)
      expect(find.text(longDay(tomorrow)), findsWidgets);
      await tester.tap(find.text('Reminder'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Call the lab');
      await tester.tap(find.text('Every weekday'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Schedule'));
      await tester.pumpAndSettle();
      final j = api.added.single;
      expect((j['kind'], j['text'], j['repeat']), ('reminder', 'Call the lab', 'weekdays'));
      expect(DateTime.parse(j['run_at'] as String).toLocal(), DateTime(tomorrow.year, tomorrow.month, tomorrow.day, 14));
      expect(find.text('Call the lab'), findsOneWidget); // on the calendar right away
    });

    testWidgets('a message needs someone to send it to', (tester) async {
      final (_, api) = await open(tester);
      await tester.tap(find.byTooltip('New'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'See you at 8');
      await tester.tap(find.text('Schedule'));
      await tester.pumpAndSettle();
      expect(find.text('Who should the message go to?'), findsOneWidget);
      expect(api.added, isEmpty);
    });

    testWidgets('week and month views; tap a day in the month to open it', (tester) async {
      await open(tester);
      await tester.tap(find.text('Week'));
      await tester.pumpAndSettle();
      expect(find.byType(TimeGrid), findsOneWidget);
      await tester.tap(find.text('Month'));
      await tester.pumpAndSettle();
      expect(find.text('Mon'), findsOneWidget);
      await tester.tap(find.text('15'));
      await tester.pumpAndSettle();
      final now = DateTime.now();
      expect(find.text(longDay(DateTime(now.year, now.month, 15))), findsOneWidget);
    });

    testWidgets('schedule from a chat: the sheet comes with that person', (tester) async {
      final (_, api) = await open(tester);
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Chats')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Hesam Jafari'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Schedule a message'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Hesam Jafari'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Happy birthday!');
      await tester.tap(find.text('Schedule'));
      await tester.pumpAndSettle();
      expect(api.added.single['chat_id'], '111');
    });
  });
}
