// The tabbed app: navigation, Chats (list, open, reply, hand to the assistant), Insights charts, Notes, Settings
// (palette, guide). The backend is the in-memory FakeApi.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:surgical_consult_assistant/models/models.dart';
import 'package:surgical_consult_assistant/screens/home_screen.dart';
import 'package:surgical_consult_assistant/services/app_state.dart';
import 'package:surgical_consult_assistant/theme.dart';
import 'package:surgical_consult_assistant/widgets/charts.dart';

import 'fake_api.dart';

AppState _state(FakeApi api) => AppState()
  ..api = api
  ..status = AppStatus.fromJson({
    'llm_ready': true,
    'telegram_configured': true,
    'telegram_connected': true,
    'telegram_account': 'Dr. Sara Lind',
    'voice': true,
    'voice_input': true,
    'voice_languages': ['ar', 'en', 'fr'],
    'relay_incoming': 'private',
  });

Widget _app(AppState s) => ChangeNotifierProvider.value(
      value: s,
      child: Builder(builder: (context) {
        final p = context.select<AppState, Palette>((s) => s.palette);
        AppColors.current = p;
        return MaterialApp(theme: buildTheme(p), home: KeyedSubtree(key: ValueKey(p.id), child: const HomeScreen()));
      }),
    );

Future<void> _open(WidgetTester tester, String tab) async {
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(tab)));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => AppColors.current = Palette.midnight);

  Future<void> phone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1170, 2532); // an iPhone screen
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
  }

  testWidgets('five tabs; the assistant welcomes you with a checklist and the languages it understands', (tester) async {
    await phone(tester);
    final s = _state(FakeApi());
    await tester.pumpWidget(_app(s));
    for (final t in ['Assistant', 'Chats', 'Calendar', 'Insights', 'Settings']) {
      expect(find.descendant(of: find.byType(NavigationBar), matching: find.text(t)), findsOneWidget);
    }
    expect(find.text('Get started'), findsOneWidget);
    expect(find.text('🎙 العربية'), findsOneWidget);
    expect(find.text('🎙 Français'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    expect(find.text('Get started'), findsNothing);
  });

  testWidgets('Chats: list with unread badge, open a chat, reply yourself', (tester) async {
    await phone(tester);
    final api = FakeApi();
    final s = _state(api);
    await tester.pumpWidget(_app(s));
    await _open(tester, 'Chats');
    expect(find.text('Hesam Jafari'), findsOneWidget);
    expect(find.text('Surgery team'), findsOneWidget);
    expect(find.text('2'), findsWidgets); // unread count on the row (and the tab badge)
    expect(s.unreadChats, 1);
    await tester.tap(find.text('Unread'));
    await tester.pumpAndSettle();
    expect(find.text('Surgery team'), findsNothing);

    await tester.tap(find.text('Hesam Jafari'));
    await tester.pumpAndSettle();
    expect(find.text('Are you free tonight?'), findsOneWidget);
    expect(find.text('Voice message · ask what was said'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'See you at 8');
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(api.chatSends.single, (chatId: '111', text: 'See you at 8', format: 'text'));
    expect(find.text('Sent to Hesam Jafari on Telegram.'), findsOneWidget);
  });

  testWidgets('a chat handed to the assistant: the box is filled and the request carries the chat', (tester) async {
    await phone(tester);
    final api = FakeApi();
    final s = _state(api);
    await tester.pumpWidget(_app(s));
    await _open(tester, 'Chats');
    await tester.tap(find.text('Hesam Jafari'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Summarize'));
    await tester.pumpAndSettle();
    expect(s.tab, 0);
    expect(find.text('About: Hesam Jafari'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Summarize this chat'), findsOneWidget);
    await tester.tap(find.byTooltip('Send to the assistant'));
    await tester.pumpAndSettle();
    expect(api.sayCalls.single.text, 'Summarize this chat');
    expect(api.sayCalls.single.context?.chatId, '111');
  });

  testWidgets('Insights: numbers and charts of your activity', (tester) async {
    await phone(tester);
    final s = _state(FakeApi());
    await tester.pumpWidget(_app(s));
    await _open(tester, 'Insights');
    await tester.pumpAndSettle();
    expect(find.text('Messages received'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expect(find.byType(ActivityChart), findsOneWidget);
    await tester.scrollUntilVisible(find.byType(HoursChart), 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('Busiest around 09:00'), findsOneWidget); // the fake's first busiest hour
    await tester.scrollUntilVisible(find.text('Languages you speak'), 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('العربية'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Who you talk with most'), 300, scrollable: find.byType(Scrollable).last);
    expect(find.text('Hesam Jafari'), findsOneWidget);
    await tester.tap(find.text('30 days'));
    await tester.pumpAndSettle();
    expect(find.text('Your last 30 days'), findsOneWidget);
  });

  testWidgets('Notes (Settings > Saved notes): listed by topic; "Add a note" goes to the assistant', (tester) async {
    await phone(tester);
    final s = _state(FakeApi());
    await tester.pumpWidget(_app(s));
    await _open(tester, 'Settings');
    await tester.scrollUntilVisible(find.text('Saved notes'), 300, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Saved notes'));
    await tester.pumpAndSettle();
    expect(find.text("Hesam's new number is +1 647 555 0100."), findsOneWidget);
    expect(find.text('HESAM'), findsOneWidget); // the topic
    await tester.tap(find.byTooltip('Add a note'));
    await tester.pumpAndSettle();
    expect(s.tab, 0);
    expect(find.widgetWithText(TextField, 'Remember that '), findsOneWidget);
  });

  testWidgets('Settings: a palette repaints the app; the guide fills the assistant box', (tester) async {
    await phone(tester);
    final s = _state(FakeApi());
    await tester.pumpWidget(_app(s));
    await _open(tester, 'Settings');
    await tester.scrollUntilVisible(find.text('Daylight'), 300, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Daylight'));
    await tester.pumpAndSettle();
    expect(s.palette.id, 'daylight');
    expect(AppColors.current.brightness, Brightness.light);
    expect(Theme.of(tester.element(find.byType(NavigationBar))).brightness, Brightness.light);

    await tester.scrollUntilVisible(find.text('What can the assistant do?'), 300, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('What can the assistant do?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Try').first);
    await tester.pumpAndSettle();
    expect(s.tab, 0);
    expect(find.widgetWithText(TextField, 'What is new on my Telegram?'), findsOneWidget);
  });
}
