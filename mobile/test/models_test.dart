import 'package:flutter_test/flutter_test.dart';
import 'package:surgical_consult_assistant/models/models.dart';

void main() {
  test('conversation messages parse roles, contacts and flags', () {
    final msgs = [
      {'id': 'm1', 'role': 'surgeon', 'content': 'Contact Dr. Lee and ask whether we should convert', 'contact_name': null,
       'meta': {'via_voice': true}, 'created_at': '2026-10-26T10:00:00Z'},
      {'id': 'm2', 'role': 'sent', 'content': 'Should we convert?\n\n— Dr. Sara Lind', 'contact_name': 'Dr. Lee',
       'meta': {'voice': false, 'simulated': true}, 'created_at': '2026-10-26T10:00:02Z'},
      {'id': 'm3', 'role': 'assistant', 'content': 'Sent to Dr. Lee.', 'contact_name': null,
       'meta': {'used': ['telegram']}, 'created_at': '2026-10-26T10:00:03Z'},
      {'id': 'm4', 'role': 'received', 'content': 'Lower the pressure to 12 mmHg.', 'contact_name': 'Dr. Lee',
       'meta': {'voice': true}, 'created_at': '2026-10-26T10:04:00Z'},
    ].map(ChatMessage.fromJson).toList();
    expect(msgs.map((m) => m.role), ['surgeon', 'sent', 'assistant', 'received']);
    expect(msgs[0].viaVoice, isTrue);
    expect(msgs[1].contactName, 'Dr. Lee');
    expect(msgs[1].simulated, isTrue);
    expect(msgs[2].used, ['telegram']);
    expect(msgs[3].isVoice, isTrue);
  });

  test('status parses', () {
    final s = AppStatus.fromJson({'llm_ready': true, 'requesting_surgeon': 'Dr. Sara Lind', 'patient_id': 'P-1001',
      'procedure': 'Laparoscopic cholecystectomy', 'telegram_configured': true, 'telegram_connected': false, 'voice': true});
    expect(s.llmReady, isTrue);
    expect(s.telegramConnected, isFalse);
    expect(s.voice, isTrue);
    expect(s.voiceInput, isFalse); // older backends do not send voice_input
    expect(AppStatus.fromJson({'voice': true, 'voice_input': true}).voiceInput, isTrue);
  });

  test('recorded voice messages: voiceInput and voiceSeconds', () {
    ChatMessage msg(Map<String, dynamic> meta) =>
        ChatMessage.fromJson({'id': 'v', 'role': 'surgeon', 'content': 'transcript', 'meta': meta, 'created_at': '2026-11-23T10:00:00Z'});
    final v = msg({'via_voice': true, 'voice_input': true, 'seconds': 7.2});
    expect(v.voiceInput, isTrue);
    expect(v.voiceSeconds, 7.2);
    expect(msg({'voice_input': true, 'seconds': 3}).voiceSeconds, 3.0);
    expect(msg({'voice_input': true, 'seconds': null}).voiceSeconds, isNull);
    expect(msg({'via_voice': true}).voiceInput, isFalse);
    expect(msg({}).voiceSeconds, isNull);
    expect(msg({'voice_input': true, 'language': 'ar'}).voiceLanguage, 'ar');
    expect(msg({'voice_input': true, 'language': ''}).voiceLanguage, isNull);
    expect(v.voiceLanguage, isNull);
  });

  test('incoming messages: sender falls back to the chat name; relays are assistant messages with meta.relay', () {
    ChatMessage msg(String role, Map<String, dynamic> meta, {String? contact}) => ChatMessage.fromJson(
        {'id': 'x', 'role': role, 'content': 'hi', 'contact_name': contact, 'meta': meta, 'created_at': '2026-11-23T10:00:00Z'});
    expect(msg('received', {'chat': 'Hesam K', 'chat_id': 1}).senderName, 'Hesam K');
    expect(msg('received', {'chat': 'Hesam K'}, contact: 'Hesam').senderName, 'Hesam');
    expect(msg('received', {}).senderName, 'Contact');
    expect(msg('received', {'chat': '  '}).chat, isNull);
    expect(msg('assistant', {'relay': true, 'chat': 'Sam'}).isRelay, isTrue);
    expect(msg('assistant', {}).isRelay, isFalse);
    expect(msg('received', {'relay': true}).isRelay, isFalse);
  });

  test('client_id: the turn id the app sent a message under', () {
    ChatMessage msg(Map<String, dynamic> meta) =>
        ChatMessage.fromJson({'id': 'v', 'role': 'surgeon', 'content': 'hi', 'meta': meta, 'created_at': '2026-11-23T10:00:00Z'});
    expect(msg({'client_id': 'abc123'}).clientId, 'abc123');
    expect(msg({}).clientId, isNull);
    expect(msg({'client_id': 7}).clientId, isNull);
  });
}
