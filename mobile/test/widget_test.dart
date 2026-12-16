import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:surgical_consult_assistant/models/models.dart';
import 'package:surgical_consult_assistant/screens/conversation_screen.dart';
import 'package:surgical_consult_assistant/services/app_state.dart';

import 'fake_api.dart';

Widget _app(AppState s) => ChangeNotifierProvider.value(
      value: s,
      child: const MaterialApp(home: Scaffold(body: ConversationScreen())),
    );

AppState _state({required bool voice, List<Map<String, dynamic>> messages = const []}) => AppState()
  ..status = AppStatus.fromJson(
      {'llm_ready': true, 'telegram_configured': true, 'telegram_connected': true, 'voice': voice, 'voice_input': voice})
  ..messages = messages.map(ChatMessage.fromJson).toList();

void main() {
  testWidgets('a recorded voice message shows as "Voice message 0:07", not its transcript', (tester) async {
    final s = _state(voice: true, messages: [
      {'id': 'm1', 'role': 'surgeon', 'content': 'قل لحسام إني سأتأخر',
       'meta': {'via_voice': true, 'voice_input': true, 'seconds': 7.2, 'language': 'ar'}, 'created_at': '2026-11-23T10:00:00Z'},
      {'id': 'm2', 'role': 'assistant', 'content': 'Sent Hesam a voice note in English.', 'meta': {'used': ['telegram']},
       'created_at': '2026-11-23T10:00:05Z'},
    ]);
    await tester.pumpWidget(_app(s));
    expect(find.text('Voice message'), findsOneWidget);
    expect(find.text('0:07'), findsOneWidget);
    expect(find.text('· العربية'), findsOneWidget); // the language it was understood in
    expect(find.text('قل لحسام إني سأتأخر'), findsNothing);
    expect(find.text('Sent Hesam a voice note in English.'), findsOneWidget);
    expect(find.byTooltip('Read aloud'), findsOneWidget); // the backend can speak replies
    expect(find.byTooltip('Record a voice message (Arabic, English or French)'), findsOneWidget);
  });

  testWidgets('two way: what someone wrote shows as their message, then as the assistant telling you about it', (tester) async {
    final s = _state(voice: true, messages: [
      {'id': 'r1', 'role': 'received', 'content': 'Ich bin heute Abend frei', 'contact_name': null,
       'meta': {'chat_id': 42, 'chat': 'Hesam K', 'voice': false, 'telegram_msg_id': 7}, 'created_at': '2026-11-23T10:01:00Z'},
      {'id': 'a1', 'role': 'assistant', 'content': 'Hesam says he is free tonight.', 'contact_name': null,
       'meta': {'relay': true, 'chat': 'Hesam K', 'chat_id': 42}, 'created_at': '2026-11-23T10:01:03Z'},
      {'id': 'r2', 'role': 'received', 'content': 'On my way', 'contact_name': 'Sam Lee',
       'meta': {'chat_id': 43, 'chat': 'sam_l'}, 'created_at': '2026-11-23T10:02:00Z'},
    ]);
    await tester.pumpWidget(_app(s));
    expect(find.text('Hesam K · Telegram'), findsOneWidget); // no contact: the chat's name
    expect(find.text('Sam Lee · Telegram'), findsOneWidget); // a contact: its name
    expect(find.text('Message from Hesam K'), findsOneWidget);
    expect(find.byIcon(Icons.mark_chat_unread_outlined), findsOneWidget);
    expect(find.text('Hesam says he is free tonight.'), findsOneWidget);
    expect(find.text('Assistant'), findsNothing); // the relay's header says who it is about instead
    expect(find.byTooltip('Read aloud'), findsOneWidget); // it can be read aloud like any answer
  });

  testWidgets('a relay is an assistant message without the read-aloud button when the backend has no voice', (tester) async {
    final s = _state(voice: false, messages: [
      {'id': 'a1', 'role': 'assistant', 'content': 'Sam says he is on his way.', 'meta': {'relay': true, 'chat': 'Sam'},
       'created_at': '2026-11-23T10:01:03Z'},
      {'id': 'a2', 'role': 'assistant', 'content': 'Sent.', 'meta': {}, 'created_at': '2026-11-23T10:01:04Z'},
    ]);
    await tester.pumpWidget(_app(s));
    expect(find.text('Message from Sam'), findsOneWidget);
    expect(find.text('Assistant'), findsOneWidget);
    expect(find.byTooltip('Read aloud'), findsNothing);
  });

  testWidgets('no speaker button when the backend has no voice; typed messages show as text', (tester) async {
    final s = _state(voice: false, messages: [
      {'id': 'm1', 'role': 'surgeon', 'content': 'Any unread messages?', 'meta': {}, 'created_at': '2026-11-23T10:00:00Z'},
      {'id': 'm2', 'role': 'assistant', 'content': 'None.', 'meta': {}, 'created_at': '2026-11-23T10:00:05Z'},
    ]);
    await tester.pumpWidget(_app(s));
    expect(find.text('Any unread messages?'), findsOneWidget);
    expect(find.byTooltip('Read aloud'), findsNothing);
  });

  testWidgets('while a voice message is with the assistant: pending voice bubble and working row', (tester) async {
    final s = _state(voice: true)
      ..pending = ''
      ..pendingVoiceSeconds = 65;
    await tester.pumpWidget(_app(s));
    expect(find.text('Voice message'), findsOneWidget);
    expect(find.text('1:05'), findsOneWidget);
    expect(find.text('Assistant is working…'), findsOneWidget);
  });

  testWidgets('mic without voice transcription explains instead of recording', (tester) async {
    final s = _state(voice: false);
    await tester.pumpWidget(_app(s));
    await tester.tap(find.byTooltip('Record a voice message (Arabic, English or French)'));
    await tester.pump();
    expect(find.textContaining('Voice messages are not available'), findsOneWidget);
  });

  // ---- read aloud vs. recording (playing would take the microphone from the take on iOS)

  testWidgets('Read aloud is disabled while a voice message is being recorded', (tester) async {
    final s = _state(voice: true, messages: [
      {'id': 'm2', 'role': 'assistant', 'content': 'None.', 'meta': {}, 'created_at': '2026-11-23T10:00:05Z'},
    ]);
    await tester.pumpWidget(_app(s));
    IconButton readAloud() => tester.widget<IconButton>(find.widgetWithIcon(IconButton, Icons.volume_up_outlined));
    expect(readAloud().onPressed, isNotNull);
    s.recording = true;
    await tester.pump();
    expect(readAloud().onPressed, isNull);
    s.recording = false;
    await tester.pump();
    expect(readAloud().onPressed, isNotNull);
  });

  test('playMessage does nothing while recording; starting a recording stops playback', () async {
    final fake = FakeApi();
    final s = _state(voice: true)..api = fake;
    s.recording = true;
    await s.playMessage('m2');
    expect(fake.speechCalls, 0);
    expect(s.playingId, isNull);

    s.recording = false;
    s.playingId = 'm2'; // as if a reply were being read aloud
    s.recording = true;
    expect(s.playingId, isNull);
  });

  // ---- a turn that fails on the phone's side: same client_id on "Try again", no retry when the backend has it

  Future<void> sendTyped(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.send); // the keyboard's send (a snack bar may cover the button)
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750)); // snack bar animation
  }

  testWidgets('"Try again" resends the same turn with the same client_id', (tester) async {
    final fake = FakeApi()..sendErrors.add(TimeoutException('no answer'));
    final s = _state(voice: true)..api = fake;
    await tester.pumpWidget(_app(s));
    await sendTyped(tester, 'Tell Hesam I am running late');

    expect(fake.sayCalls, hasLength(1));
    final id = fake.sayCalls.single.clientId!;
    expect(id.length, greaterThanOrEqualTo(24));
    expect(find.text('Try again'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Tell Hesam I am running late'), findsOneWidget); // kept in the box

    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(fake.sayCalls, hasLength(2));
    expect(fake.sayCalls[1].clientId, id);
    expect(fake.sayCalls[1].text, 'Tell Hesam I am running late');
    expect(s.messages.where((m) => m.role == 'surgeon'), hasLength(1));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('the "Try again" snack bar is not persistent: it goes after a while', (tester) async {
    final fake = FakeApi()..sendErrors.add(TimeoutException('no answer'));
    final s = _state(voice: true)..api = fake;
    await tester.pumpWidget(_app(s));
    await sendTyped(tester, 'Any unread messages?');
    expect(find.text('Try again'), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
  });

  testWidgets('sending the same words again after a failure reuses the id; new words get a new one', (tester) async {
    final fake = FakeApi()..sendErrors.addAll([const SocketException('dropped'), const SocketException('dropped')]);
    final s = _state(voice: true)..api = fake;
    await tester.pumpWidget(_app(s));
    await sendTyped(tester, 'Any unread messages?');
    await sendTyped(tester, 'Any unread messages?');
    expect(fake.sayCalls[1].clientId, fake.sayCalls[0].clientId);
    await sendTyped(tester, 'Who wrote to me today?');
    expect(fake.sayCalls[2].clientId, isNot(fake.sayCalls[0].clientId));
  });

  testWidgets('no "Try again" when the backend already has the turn: it is still being handled', (tester) async {
    final fake = FakeApi()
      ..sendErrors.add(TimeoutException('no answer'))
      ..failedSendsArrive = true;
    final s = _state(voice: true)..api = fake;
    await tester.pumpWidget(_app(s));
    await sendTyped(tester, 'Send Sam a voice message: on my way');

    expect(find.text('Try again'), findsNothing);
    expect(find.textContaining('reached the assistant'), findsOneWidget);
    expect(s.hasTurn(fake.sayCalls.single.clientId!), isTrue);
    expect(find.text('Done.'), findsOneWidget); // the conversation was fetched and shown
    expect(find.widgetWithText(TextField, 'Send Sam a voice message: on my way'), findsNothing);
    expect(fake.sayCalls, hasLength(1));
  });

  testWidgets('the "Try again" goes away once a poll shows the turn arrived after all', (tester) async {
    final fake = FakeApi()..sendErrors.add(TimeoutException('no answer'));
    final s = _state(voice: true)..api = fake;
    await tester.pumpWidget(_app(s));
    await sendTyped(tester, 'Ask Hesam whether he is free tonight');
    expect(find.text('Try again'), findsOneWidget);

    // what the 2-second poll does: the backend did get it
    final id = fake.sayCalls.single.clientId!;
    s.messages = [
      ChatMessage.fromJson({'id': 's1', 'role': 'surgeon', 'content': 'Ask Hesam whether he is free tonight', 'meta': {'client_id': id},
        'created_at': '2026-11-23T10:00:00Z'}),
    ];
    s.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsNothing);
    expect(find.widgetWithText(TextField, 'Ask Hesam whether he is free tonight'), findsNothing); // the box is cleared
    expect(fake.sayCalls, hasLength(1));
  });
}
