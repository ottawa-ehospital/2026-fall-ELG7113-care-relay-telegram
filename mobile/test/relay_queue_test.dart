import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:surgical_consult_assistant/models/models.dart';
import 'package:surgical_consult_assistant/services/app_state.dart';
import 'package:surgical_consult_assistant/services/relay_queue.dart';

import 'fake_api.dart';

ChatMessage _relay(String id, {String chat = 'Hesam'}) => ChatMessage.fromJson({
      'id': id,
      'role': 'assistant',
      'content': '$chat says hi',
      'meta': {'relay': true, 'chat': chat, 'chat_id': 1},
      'created_at': '2026-11-23T10:00:00Z',
    });

ChatMessage _plain(String id, String role) =>
    ChatMessage.fromJson({'id': id, 'role': role, 'content': 'x', 'meta': {}, 'created_at': '2026-11-23T10:00:00Z'});

/// AppState with the audio left out: records what it was asked to read aloud. [finish] is the player saying it is done.
class _SpeakingState extends AppState {
  final played = <String>[];

  @override
  Future<void> playMessage(String id) async {
    if (api == null || recording) return;
    played.add(id);
    playingId = id;
    notifyListeners();
  }

  void finish() => playbackCompleted();
}

/// A backend whose next conversation read answers only when [release]d, with what it held when it was asked.
class _SlowApi extends FakeApi {
  Completer<void>? _gate;

  void release() => _gate?.complete();

  @override
  Future<List<ChatMessage>> conversation() async {
    if (_gate == null) return super.conversation(); // the first read (connecting) answers at once
    final snapshot = await super.conversation();
    await _gate!.future;
    return snapshot;
  }

  void hold() => _gate = Completer<void>();
}

Future<_SpeakingState> _connected(FakeApi fake, {bool voice = true}) async {
  final s = _SpeakingState()
    ..status = AppStatus.fromJson({'llm_ready': true, 'telegram_connected': true, 'voice': voice, 'voice_input': voice})
    ..api = fake;
  // what connect() does with the conversation it loads: all of it counts as heard
  s.messages = await fake.conversation();
  s.relayQueue
    ..reset()
    ..markSeen(s.messages);
  return s;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('RelayQueue', () {
    test('only relays never seen before are queued, in conversation order', () {
      final q = RelayQueue()..markSeen([_relay('old'), _plain('s1', 'surgeon')]);
      final added = q.offer([_relay('old'), _plain('r1', 'received'), _relay('n1'), _plain('a1', 'assistant'), _relay('n2')], canSpeak: true);
      expect(added, ['n1', 'n2']);
      expect(q.queued, ['n1', 'n2']);
      // the next poll brings the same conversation: nothing new
      expect(q.offer([_relay('old'), _relay('n1'), _relay('n2')], canSpeak: true), isEmpty);
      expect(q.next(canSpeak: true), 'n1');
      expect(q.next(canSpeak: true), 'n2');
      expect(q.next(canSpeak: true), isNull);
    });

    test('a received message or a normal answer is never queued', () {
      final q = RelayQueue();
      expect(q.offer([_plain('r1', 'received'), _plain('a1', 'assistant'), _plain('s1', 'surgeon')], canSpeak: true), isEmpty);
    });

    test('relays that arrive while speaking is not allowed are skipped for good', () {
      final q = RelayQueue();
      expect(q.offer([_relay('n1')], canSpeak: false), isEmpty);
      expect(q.isEmpty, isTrue);
      // allowed again: n1 is not read out late, only what is new
      expect(q.offer([_relay('n1'), _relay('n2')], canSpeak: true), ['n2']);
    });

    test('waiting relays are dropped once speaking is no longer allowed (e.g. a recording started)', () {
      final q = RelayQueue()..offer([_relay('n1'), _relay('n2')], canSpeak: true);
      expect(q.next(canSpeak: false), isNull);
      expect(q.isEmpty, isTrue);
    });

    test('a burst keeps only the latest few', () {
      final q = RelayQueue();
      final added = q.offer([for (var i = 0; i < 8; i++) _relay('n$i')], canSpeak: true);
      expect(q.queued, ['n3', 'n4', 'n5', 'n6', 'n7']);
      expect(added, q.queued);
    });

    test('clear drops the queue but keeps what was seen; reset forgets everything', () {
      final q = RelayQueue()..offer([_relay('n1')], canSpeak: true);
      q.clear();
      expect(q.isEmpty, isTrue);
      expect(q.offer([_relay('n1')], canSpeak: true), isEmpty);
      q.reset();
      expect(q.offer([_relay('n1')], canSpeak: true), ['n1']);
    });
  });

  group('AppState reads incoming messages aloud', () {
    test('what is there at connect is not read; new ones are read one after another, in order', () async {
      final fake = FakeApi()..incoming('Old friend', 'from yesterday');
      final s = await _connected(fake);
      await s.pollNow();
      expect(s.played, isEmpty);

      final a = fake.incoming('Hesam', 'I am free tonight');
      final b = fake.incoming('Sam', 'On my way');
      await s.pollNow();
      expect(s.played, [a]); // one at a time
      expect(s.relayQueue.queued, [b]);

      final c = fake.incoming('Lee', 'Call me');
      await s.pollNow(); // arrives while a is being read: waits its turn, a is not interrupted
      expect(s.played, [a]);
      expect(s.playingId, a);

      s.finish();
      expect(s.played, [a, b]);
      s.finish();
      expect(s.played, [a, b, c]);
      s.finish();
      expect(s.playingId, isNull);
      await s.pollNow();
      expect(s.played, [a, b, c]); // each one once
    });

    test('a received message on its own (no relay) is not read aloud', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      fake.incoming('Hesam', 'hi', relay: false);
      await s.pollNow();
      expect(s.played, isEmpty);
    });

    test('nothing is read while "Speak replies" is off, or when the backend has no voice', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      await s.setSpeakReplies(false);
      fake.incoming('Hesam', 'hi');
      await s.pollNow();
      expect(s.played, isEmpty);
      await s.setSpeakReplies(true);
      await s.pollNow();
      expect(s.played, isEmpty); // skipped, not read out late

      final noVoice = await _connected(FakeApi(), voice: false);
      (noVoice.api as FakeApi).incoming('Sam', 'hi');
      await noVoice.pollNow();
      expect(noVoice.played, isEmpty);
    });

    test('nothing is read in the background', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      s.setLifecycle(AppLifecycleState.paused);
      fake.incoming('Hesam', 'hi');
      await s.pollNow();
      expect(s.played, isEmpty);
      s.setLifecycle(AppLifecycleState.resumed);
      await s.pollNow();
      expect(s.played, isEmpty);
      final b = fake.incoming('Sam', 'back now');
      await s.pollNow();
      expect(s.played, [b]);
    });

    test('what arrived while the app was suspended (no polls) is not read out in a burst on return', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      s.setLifecycle(AppLifecycleState.paused); // iOS suspends the app: no polls at all meanwhile
      fake
        ..incoming('Hesam', 'one')
        ..incoming('Anna', 'two');
      s.setLifecycle(AppLifecycleState.resumed);
      await s.pollNow(); // the first poll after coming back only marks them as seen
      expect(s.played, isEmpty);
      expect(s.messages.where((m) => m.isRelay), hasLength(2)); // still shown in the conversation
      final c = fake.incoming('Sam', 'now');
      await s.pollNow();
      expect(s.played, [c]);
    });

    test('a call or Siri that paused playback does not leave the app stuck "playing"', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      final a = fake.incoming('Hesam', 'one');
      await s.pollNow();
      expect(s.playingId, a);
      s.setLifecycle(AppLifecycleState.inactive); // a call comes in over the app; no completion event follows
      s.setLifecycle(AppLifecycleState.resumed);
      expect(s.playingId, isNull);
      final b = fake.incoming('Sam', 'two');
      await s.pollNow();
      expect(s.played, [a, b]);
    });

    test('a poll that was on its way when a new conversation started is thrown away', () async {
      final fake = _SlowApi();
      final s = await _connected(fake);
      fake
        ..incoming('Hesam', 'old message')
        ..hold();
      final poll = s.pollNow(); // waits on the slow answer
      await s.newConversation();
      fake.release();
      await poll;
      expect(s.messages, isEmpty); // the old conversation does not come back
      expect(s.played, isEmpty);
    });

    test('nothing is read while recording; starting a recording drops the waiting ones', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      s.recording = true;
      fake.incoming('Hesam', 'hi');
      await s.pollNow();
      expect(s.played, isEmpty);
      s.recording = false;

      final a = fake.incoming('Sam', 'one');
      fake.incoming('Lee', 'two');
      await s.pollNow();
      expect(s.played, [a]);
      s.recording = true; // stops a and drops Lee's
      expect(s.playingId, isNull);
      expect(s.relayQueue.isEmpty, isTrue);
      s.recording = false;
      s.finish();
      expect(s.played, [a]);
    });

    test('nothing is read while a turn is with the assistant', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      s.pending = 'Tell Hesam I am late';
      fake.incoming('Hesam', 'hi');
      await s.pollNow(); // the poll waits while a turn is pending
      expect(s.played, isEmpty);
      s.pending = null;
      // the turn's answer brought the conversation: shown, not read out afterwards
      await s.say('Any news?');
      await s.pollNow();
      expect(s.played, isEmpty);
    });

    test('stopping playback, a new conversation or disconnecting clears the queue', () async {
      final fake = FakeApi();
      final s = await _connected(fake);
      fake
        ..incoming('Hesam', 'one')
        ..incoming('Sam', 'two');
      await s.pollNow();
      expect(s.relayQueue.queued, hasLength(1));
      s.stopPlayback();
      expect(s.relayQueue.isEmpty, isTrue);
      s.finish();
      expect(s.played, hasLength(1));

      fake
        ..incoming('Lee', 'three')
        ..incoming('Ann', 'four');
      await s.pollNow();
      expect(s.relayQueue.queued, hasLength(1));
      await s.newConversation();
      expect(s.relayQueue.isEmpty, isTrue);
      expect(s.playingId, isNull);

      fake
        ..incoming('Kim', 'five')
        ..incoming('Bo', 'six');
      await s.pollNow();
      expect(s.played, hasLength(3)); // Kim's, read after the new conversation started
      expect(s.relayQueue.queued, hasLength(1));
      s.disconnect();
      expect(s.relayQueue.isEmpty, isTrue);
    });
  });
}
