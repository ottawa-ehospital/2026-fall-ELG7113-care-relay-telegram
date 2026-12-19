import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/models.dart';

/// HTTP client for the FastAPI backend. Every request carries the access code (lets the app use the backend) and
/// this install's private user id (the backend only ever shows this user their own conversation and Telegram login).
class ApiClient {
  ApiClient(this.baseUrl, {this.accessCode = '', this.userId = ''});

  final String baseUrl;
  final String accessCode;
  final String userId;

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (accessCode.isNotEmpty) 'X-Access-Code': accessCode,
        if (userId.isNotEmpty) 'X-User-Id': userId,
      };

  Uri _u(String path) => Uri.parse('$baseUrl/api$path');

  Future<dynamic> _get(String path) async => _decode(await http.get(_u(path), headers: _headers).timeout(const Duration(seconds: 20)));

  Future<dynamic> _post(String path, [Object? body, Duration timeout = const Duration(seconds: 60)]) async =>
      _decode(await http.post(_u(path), headers: _headers, body: jsonEncode(body ?? {})).timeout(timeout));

  dynamic _decode(http.Response r) {
    if (r.statusCode >= 400) {
      String detail = r.body;
      try {
        detail = jsonDecode(r.body)['detail'].toString();
      } catch (_) {}
      throw ApiException(r.statusCode, detail);
    }
    return r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
  }

  List<ChatMessage> _messages(dynamic j) => (j as List).map((e) => ChatMessage.fromJson(e)).toList();

  Future<void> health() async => _decode(await http.get(Uri.parse('$baseUrl/health')).timeout(const Duration(seconds: 15)));

  Future<AppStatus> status() async => AppStatus.fromJson(await _get('/status'));
  Future<List<Contact>> contacts() async => (await _get('/contacts') as List).map((e) => Contact.fromJson(e)).toList();
  Future<List<ChatMessage>> conversation() async => _messages(await _get('/conversation'));

  /// The agent may take several tool rounds (search chats, read, translate, send a voice note...), so allow time.
  static const _agentTimeout = Duration(seconds: 180);

  /// Tell the assistant something. Returns the whole conversation, including its answer.
  /// [clientId]: this turn's id (see [ChatMessage.clientId]); sending the same id again never makes the agent act twice.
  /// [context]: the Telegram chat you have open (Chats tab), so "reply to him" or "summarize this" means that chat.
  Future<List<ChatMessage>> say(String text, {bool viaVoice = false, String? clientId, ChatContext? context}) async =>
      _messages(await _post(
          '/conversation',
          {'text': text, 'via_voice': viaVoice, if (clientId != null) 'client_id': clientId, 'tz_offset_minutes': _tz, ...?context?.toJson()},
          _agentTimeout));

  /// Say it by voice: a WAV recording, transcribed by the backend (in the user's languages: Arabic, English or French by default). Returns the whole conversation.
  Future<List<ChatMessage>> sayVoice(Uint8List wav, {double? seconds, String? clientId, ChatContext? context}) async =>
      _messages(await _post(
          '/conversation/voice',
          {
            'audio_base64': base64Encode(wav),
            'mime': 'audio/wav',
            'seconds': seconds,
            if (clientId != null) 'client_id': clientId,
            'tz_offset_minutes': _tz,
            ...?context?.toJson(),
          },
          _agentTimeout));

  // ---- Chats tab
  Future<List<TgChat>> chats({int limit = 60}) async =>
      (await _get('/telegram/chats?limit=$limit') as List).map((e) => TgChat.fromJson(e)).toList();
  Future<List<TgMessage>> chatMessages(String chatId, {int limit = 50}) async =>
      (await _get('/telegram/chats/${Uri.encodeComponent(chatId)}/messages?limit=$limit') as List).map((e) => TgMessage.fromJson(e)).toList();

  /// Reply in a chat yourself: text, or a voice note read by text-to-speech. Returns (sent?, what happened).
  Future<(bool, String)> sendToChat(String chatId, String text, {String format = 'text'}) async {
    final j = await _post('/telegram/chats/${Uri.encodeComponent(chatId)}/send', {'text': text, 'format': format}, const Duration(seconds: 90));
    return (j['ok'] == true, '${j['detail'] ?? ''}');
  }

  /// The phone's offset from UTC in minutes: "tomorrow at 9" means 9 on this phone's clock.
  static int get _tz => DateTime.now().timeZoneOffset.inMinutes;

  // ---- Calendar tab: scheduled messages, reminders and requests to the assistant
  /// (what is coming up, soonest first; what already ran, failed or was cancelled)
  Future<(List<ScheduledItem>, List<ScheduledItem>)> schedule() async {
    final j = await _get('/schedule');
    List<ScheduledItem> list(dynamic v) => (v as List? ?? const []).map((e) => ScheduledItem.fromJson(e)).toList();
    return (list(j['upcoming']), list(j['history']));
  }

  /// [kind]: message (to [chatId], or a [recipient] name the backend resolves), reminder, or agent. [runAt]: local time.
  Future<ScheduledItem> addSchedule({
    required String kind,
    required String text,
    required DateTime runAt,
    String repeat = 'none',
    String? chatId,
    String? recipient,
    String format = 'text',
  }) async =>
      ScheduledItem.fromJson(await _post('/schedule', {
        'kind': kind,
        'text': text,
        'run_at': runAt.toUtc().toIso8601String(),
        'repeat': repeat,
        if (chatId != null) 'chat_id': chatId,
        if (recipient != null) 'recipient': recipient,
        'format': format,
        'tz_offset_minutes': _tz,
      }));

  Future<void> cancelSchedule(String id) async =>
      _decode(await http.delete(_u('/schedule/${Uri.encodeComponent(id)}'), headers: _headers).timeout(const Duration(seconds: 20)));
  Future<ScheduledItem> runScheduleNow(String id) async =>
      ScheduledItem.fromJson(await _post('/schedule/${Uri.encodeComponent(id)}/run', {}, const Duration(seconds: 120)));

  // ---- Insights tab
  /// Counted in the phone's local time (days and hours).
  Future<Stats> stats({int days = 7}) async =>
      Stats.fromJson(await _get('/stats?days=$days&tz_offset_minutes=${DateTime.now().timeZoneOffset.inMinutes}'));

  /// An assistant message spoken aloud: MP3 bytes.
  Future<Uint8List> speech(String messageId) async {
    final r = await http.get(_u('/conversation/${Uri.encodeComponent(messageId)}/speech'), headers: _headers).timeout(const Duration(seconds: 60));
    if (r.statusCode >= 400) _decode(r); // throws ApiException with the backend's detail
    return r.bodyBytes;
  }

  Future<void> clearConversation() async =>
      _decode(await http.delete(_u('/conversation'), headers: _headers).timeout(const Duration(seconds: 20)));

  Future<List<Memory>> memories() async => (await _get('/memory') as List).map((e) => Memory.fromJson(e)).toList();
  Future<void> deleteMemory(String id) async =>
      _decode(await http.delete(_u('/memory/$id'), headers: _headers).timeout(const Duration(seconds: 20)));

  Future<Map<String, dynamic>> syncContacts() async => Map<String, dynamic>.from(await _post('/telegram/sync-contacts'));

  // ---- Connect Telegram (phone -> code -> optional two-step password)
  Future<TelegramSetup> _setupPost(String path, [Object? body]) async => TelegramSetup.fromJson(await _post(path, body));

  Future<TelegramSetup> telegramSetup() async => TelegramSetup.fromJson(await _get('/telegram/setup'));
  Future<TelegramSetup> telegramStart(String phone, {int? apiId, String? apiHash}) =>
      _setupPost('/telegram/login/start', {'phone': phone, 'api_id': apiId, 'api_hash': apiHash});
  Future<TelegramSetup> telegramQr({int? apiId, String? apiHash}) => _setupPost('/telegram/login/qr', {'api_id': apiId, 'api_hash': apiHash});
  /// The QR code on another screen: a temporary link (qrLink) to open in any browser.
  Future<TelegramSetup> telegramQrLink({int? apiId, String? apiHash}) =>
      _setupPost('/telegram/login/qr-link', {'api_id': apiId, 'api_hash': apiHash});
  Future<TelegramSetup> telegramResend() => _setupPost('/telegram/login/resend');
  Future<TelegramSetup> telegramCode(String code) => _setupPost('/telegram/login/code', {'code': code});
  Future<TelegramSetup> telegramPassword(String password) => _setupPost('/telegram/login/password', {'password': password});
  Future<TelegramSetup> telegramCancel() => _setupPost('/telegram/login/cancel');
  Future<TelegramSetup> telegramLogout() => _setupPost('/telegram/logout');
}

class ApiException implements Exception {
  final int status;
  final String message;
  ApiException(this.status, this.message);
  @override
  String toString() => message;
}

/// The Telegram chat you have open while talking to the assistant (see [ApiClient.say]).
class ChatContext {
  final String chatId, name;
  const ChatContext(this.chatId, this.name);
  Map<String, dynamic> toJson() => {'context_chat_id': chatId, 'context_chat_name': name};
}
