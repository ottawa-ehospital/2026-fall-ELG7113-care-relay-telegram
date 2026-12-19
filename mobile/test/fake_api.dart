import 'dart:typed_data';

import 'package:surgical_consult_assistant/models/models.dart';
import 'package:surgical_consult_assistant/services/api_client.dart';

/// A backend in memory, for widget tests: records what the app sends and can fail on purpose.
class FakeApi extends ApiClient {
  FakeApi() : super('http://fake');

  /// Errors thrown by the next say / sayVoice calls, in order (then they succeed).
  final List<Object> sendErrors = [];

  /// Whether a failed send still reached the backend (as when the phone gives up waiting but the backend goes on).
  bool failedSendsArrive = false;

  final List<({String text, String? clientId, ChatContext? context})> sayCalls = [];
  final List<({double? seconds, String? clientId})> voiceCalls = [];
  int speechCalls = 0;
  final List<Map<String, dynamic>> _stored = [];
  int _ids = 0; // like the backend's uuids: an id is never used twice, also not after clearConversation
  String _id(String prefix) => '$prefix${_ids++}';

  List<ChatMessage> get _conversation => _stored.map(ChatMessage.fromJson).toList();

  void _store(String text, String? clientId, {bool voice = false}) {
    if (_stored.any((m) => m['meta']['client_id'] == clientId && clientId != null)) return; // same turn: once
    _stored.add({
      'id': _id('s'),
      'role': 'surgeon',
      'content': text,
      'meta': {if (clientId != null) 'client_id': clientId, if (voice) 'voice_input': true},
      'created_at': '2026-11-23T10:00:00Z',
    });
    _stored.add({'id': _id('a'), 'role': 'assistant', 'content': 'Done.', 'meta': {}, 'created_at': '2026-11-23T10:00:01Z'});
  }

  @override
  Future<List<ChatMessage>> say(String text, {bool viaVoice = false, String? clientId, ChatContext? context}) async {
    sayCalls.add((text: text, clientId: clientId, context: context));
    if (sendErrors.isNotEmpty) {
      if (failedSendsArrive) _store(text, clientId);
      throw sendErrors.removeAt(0);
    }
    _store(text, clientId);
    return _conversation;
  }

  @override
  Future<List<ChatMessage>> sayVoice(Uint8List wav, {double? seconds, String? clientId, ChatContext? context}) async {
    voiceCalls.add((seconds: seconds, clientId: clientId));
    if (sendErrors.isNotEmpty) {
      if (failedSendsArrive) _store('(voice)', clientId, voice: true);
      throw sendErrors.removeAt(0);
    }
    _store('(voice)', clientId, voice: true);
    return _conversation;
  }

  /// Someone wrote to the Telegram account: the received message and, as the backend adds a few seconds later, the
  /// assistant's spoken-style summary of it (a relay). Returns the relay's id.
  String incoming(String chat, String text, {String? summary, int chatId = 42, bool relay = true}) {
    _stored.add({
      'id': _id('r'),
      'role': 'received',
      'content': text,
      'contact_name': null,
      'meta': {'chat_id': chatId, 'chat': chat, 'voice': false, 'telegram_msg_id': _stored.length},
      'created_at': '2026-11-23T10:01:00Z',
    });
    final id = _id('a');
    if (relay) {
      _stored.add({
        'id': id,
        'role': 'assistant',
        'content': summary ?? '$chat says: $text',
        'meta': {'relay': true, 'chat': chat, 'chat_id': chatId},
        'created_at': '2026-11-23T10:01:03Z',
      });
    }
    return id;
  }

  @override
  Future<List<ChatMessage>> conversation() async => _conversation;

  @override
  Future<void> clearConversation() async => _stored.clear();

  @override
  Future<Uint8List> speech(String messageId) async {
    speechCalls++;
    return Uint8List(0);
  }

  // ---- Chats and Insights tabs
  List<Map<String, dynamic>> fakeChats = [
    {'chat_id': '111', 'name': 'Hesam Jafari', 'kind': 'person', 'username': 'hesamj', 'unread': 2,
     'last_text': 'Are you free tonight?', 'last_date': '2026-11-24T09:00:00Z', 'last_out': false},
    {'chat_id': '-100500', 'name': 'Surgery team', 'kind': 'group', 'unread': 0,
     'last_text': 'OR 3 at 2 pm', 'last_date': '2026-11-24T08:00:00Z', 'last_out': true},
  ];
  final List<({String chatId, String text, String format})> chatSends = [];

  @override
  Future<List<TgChat>> chats({int limit = 60}) async => fakeChats.map(TgChat.fromJson).toList();

  @override
  Future<List<TgMessage>> chatMessages(String chatId, {int limit = 50}) async => [
        TgMessage.fromJson({'id': 10, 'date': '2026-11-24T08:59:00Z', 'sender': 'Hesam Jafari', 'out': false, 'text': 'Are you free tonight?'}),
        TgMessage.fromJson({'id': 11, 'date': '2026-11-24T09:00:00Z', 'sender': 'Hesam Jafari', 'out': false, 'text': '[voice message]', 'voice': true}),
        TgMessage.fromJson({'id': 12, 'date': '2026-11-24T09:01:00Z', 'sender': 'me', 'out': true, 'text': 'Yes, at 8'}),
      ];

  @override
  Future<(bool, String)> sendToChat(String chatId, String text, {String format = 'text'}) async {
    chatSends.add((chatId: chatId, text: text, format: format));
    return (true, 'Sent to Hesam Jafari on Telegram.');
  }

  @override
  Future<Stats> stats({int days = 7}) async => Stats.fromJson({
        'days': [
          for (var i = 0; i < days; i++) {'day': '2026-11-${(18 + i).toString().padLeft(2, '0')}', 'sent': i, 'received': i * 2, 'requests': 1}
        ],
        'hours': [for (var h = 0; h < 24; h++) h >= 8 && h <= 20 ? (h % 5) + 1 : 0],
        'top_people': [{'name': 'Hesam Jafari', 'count': 9}, {'name': 'Anna', 'count': 4}],
        'sent': 21, 'received': 42, 'voice_requests': 5, 'text_requests': 7, 'voice_received': 3,
        'languages': [{'name': 'ar', 'count': 3}, {'name': 'fr', 'count': 2}],
        'tools': [{'name': 'telegram', 'count': 10}, {'name': 'memory', 'count': 2}],
        'memories': 4, 'contacts': 30,
      });

  @override
  Future<List<Contact>> contacts() async => [
        Contact.fromJson({'id': 'c1', 'name': 'Anna Berg', 'linked': true}),
        Contact.fromJson({'id': 'c2', 'name': 'Hesam Jafari', 'linked': true}),
      ];

  @override
  Future<List<Memory>> memories() async => [
        Memory.fromJson({'id': 'm1', 'about': 'Hesam', 'text': "Hesam's new number is +1 647 555 0100.", 'created_at': '2026-11-24T09:00:00Z'}),
      ];

  // ---- Calendar tab
  final List<Map<String, dynamic>> scheduled = [];
  final List<Map<String, dynamic>> added = [];
  final List<String> cancelled = [];

  @override
  Future<(List<ScheduledItem>, List<ScheduledItem>)> schedule() async => (
        scheduled.where((j) => j['status'] == 'pending').map(ScheduledItem.fromJson).toList(),
        scheduled.where((j) => j['status'] != 'pending').map(ScheduledItem.fromJson).toList(),
      );

  @override
  Future<ScheduledItem> addSchedule({
    required String kind,
    required String text,
    required DateTime runAt,
    String repeat = 'none',
    String? chatId,
    String? recipient,
    String format = 'text',
  }) async {
    final j = {
      'id': _id('t'), 'kind': kind, 'text': text, 'run_at': runAt.toUtc().toIso8601String(), 'repeat': repeat,
      'status': 'pending', 'chat_id': chatId, 'recipient_name': chatId == '111' ? 'Hesam Jafari' : recipient, 'format': format,
    };
    added.add(j);
    scheduled.add(j);
    return ScheduledItem.fromJson(j);
  }

  @override
  Future<void> cancelSchedule(String id) async {
    cancelled.add(id);
    scheduled.removeWhere((j) => j['id'] == id);
  }
}
