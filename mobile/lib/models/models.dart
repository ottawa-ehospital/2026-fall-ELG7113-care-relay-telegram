// Data models mirroring the backend API (backend/app/schemas.py).
import 'package:flutter/widgets.dart' show StringCharacters;

DateTime _date(dynamic v) => DateTime.parse(v as String).toLocal();

class AppStatus {
  /// voice: the backend can speak (TTS) replies and voice notes. voiceInput: it can transcribe your recorded voice.
  final bool llmReady, telegramConfigured, telegramConnected, voice, voiceInput;
  final String requestingSurgeon;
  final String? telegramAccount, telegramError;
  final List<String> voiceLanguages; // e.g. ["ar", "en", "fr"]; empty = any language
  final String relayIncoming; // private (everyone who writes privately) | messaged (only people you messaged)
  AppStatus.fromJson(Map<String, dynamic> j)
      : llmReady = j['llm_ready'] ?? false,
        telegramConfigured = j['telegram_configured'] ?? false,
        telegramConnected = j['telegram_connected'] ?? false,
        voice = j['voice'] ?? false,
        voiceInput = j['voice_input'] ?? false,
        requestingSurgeon = j['requesting_surgeon'] ?? '',
        telegramAccount = j['telegram_account'],
        telegramError = j['telegram_error'],
        voiceLanguages = List<String>.from(j['voice_languages'] ?? const []),
        relayIncoming = j['relay_incoming'] ?? 'private';
}

/// The languages voice requests are understood in, each in its own name.
const languageNames = {'ar': 'العربية', 'en': 'English', 'fr': 'Français', 'es': 'Español', 'de': 'Deutsch', 'fa': 'فارسی'};

/// One of your Telegram chats (Chats tab).
class TgChat {
  final String chatId, name, kind, lastText;
  final String? username;
  final int unread;
  final DateTime? lastDate;
  final bool lastOut;
  TgChat.fromJson(Map<String, dynamic> j)
      : chatId = '${j['chat_id']}',
        name = j['name'] ?? '',
        kind = j['kind'] ?? 'person',
        username = j['username'],
        unread = (j['unread'] as num?)?.toInt() ?? 0,
        lastText = j['last_text'] ?? '',
        lastDate = j['last_date'] == null ? null : _date(j['last_date']),
        lastOut = j['last_out'] ?? false;

  bool get isPerson => kind == 'person';
  bool get isGroup => kind == 'group';

  /// Two letters for the avatar ("Hesam Jafari" -> "HJ").
  String get initials {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return '?';
    return (words.first.characters.first + (words.length > 1 ? words[1].characters.first : '')).toUpperCase();
  }
}

/// One message of a Telegram chat (Chats tab > a chat).
class TgMessage {
  final int id;
  final DateTime? date;
  final String sender, text;
  final bool out, voice;
  TgMessage.fromJson(Map<String, dynamic> j)
      : id = (j['id'] as num).toInt(),
        date = j['date'] == null ? null : _date(j['date']),
        sender = j['sender'] ?? '',
        text = j['text'] ?? '',
        out = j['out'] ?? false,
        voice = j['voice'] ?? false;
}

class DayCount {
  final DateTime day;
  final int sent, received, requests;
  DayCount.fromJson(Map<String, dynamic> j)
      : day = DateTime.parse(j['day'] as String),
        sent = (j['sent'] as num?)?.toInt() ?? 0,
        received = (j['received'] as num?)?.toInt() ?? 0,
        requests = (j['requests'] as num?)?.toInt() ?? 0;
}

class NameCount {
  final String name;
  final int count;
  const NameCount(this.name, this.count);
  NameCount.fromJson(Map<String, dynamic> j)
      : name = '${j['name']}',
        count = (j['count'] as num?)?.toInt() ?? 0;
}

/// Numbers for the Insights tab (GET /api/stats).
class Stats {
  final List<DayCount> days;
  final List<int> hours; // Telegram messages per hour of the day (local time), 24 values
  final List<NameCount> topPeople, languages, tools;
  final int sent, received, voiceRequests, textRequests, voiceReceived, memories, contacts;
  Stats.fromJson(Map<String, dynamic> j)
      : days = (j['days'] as List? ?? const []).map((e) => DayCount.fromJson(e)).toList(),
        hours = List<int>.from((j['hours'] as List? ?? List.filled(24, 0)).map((e) => (e as num).toInt())),
        topPeople = _counts(j['top_people']),
        languages = _counts(j['languages']),
        tools = _counts(j['tools']),
        sent = (j['sent'] as num?)?.toInt() ?? 0,
        received = (j['received'] as num?)?.toInt() ?? 0,
        voiceRequests = (j['voice_requests'] as num?)?.toInt() ?? 0,
        textRequests = (j['text_requests'] as num?)?.toInt() ?? 0,
        voiceReceived = (j['voice_received'] as num?)?.toInt() ?? 0,
        memories = (j['memories'] as num?)?.toInt() ?? 0,
        contacts = (j['contacts'] as num?)?.toInt() ?? 0;

  static List<NameCount> _counts(dynamic v) => (v as List? ?? const []).map((e) => NameCount.fromJson(e)).toList();

  int get requests => voiceRequests + textRequests;
}

/// Where the Telegram login stands (Connect Telegram). Never contains the API hash or the session.
class TelegramSetup {
  final bool hasApiCredentials, loggedIn, connected;
  final int? apiId;
  final String? account, error, phoneHint, codeDelivery, resendLabel, qrUrl, qrLink, loginError;
  final String step; // idle | code_sent | qr_waiting | password_needed
  TelegramSetup.fromJson(Map<String, dynamic> j)
      : hasApiCredentials = j['has_api_credentials'] ?? false,
        loggedIn = j['logged_in'] ?? false,
        connected = j['connected'] ?? false,
        apiId = j['api_id'],
        account = j['account'],
        error = j['error'],
        phoneHint = j['phone_hint'],
        codeDelivery = j['code_delivery'],
        resendLabel = j['resend_label'],
        qrUrl = j['qr_url'],
        qrLink = j['qr_link'], // the QR code in any browser, for another screen
        loginError = j['login_error'],
        step = j['step'] ?? 'idle';
}

class Contact {
  final String id, name;
  final bool linked;
  Contact.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        name = j['name'],
        linked = j['linked'] ?? false;
}

/// One line of the conversation.
/// role: surgeon (you) | assistant | sent (went out on Telegram) | received (anything that came into your Telegram)
/// An assistant message with meta.relay is the assistant telling you what someone just wrote (see [isRelay]).
class ChatMessage {
  final String id, role, content;
  final String? contactName;
  final Map<String, dynamic> meta;
  final DateTime createdAt;
  ChatMessage.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        role = j['role'],
        content = j['content'],
        contactName = j['contact_name'],
        meta = Map<String, dynamic>.from(j['meta'] ?? const {}),
        createdAt = _date(j['created_at']);

  bool get viaVoice => meta['via_voice'] == true;
  /// A message you recorded in the app (transcribed by the backend). The app shows it as a voice chip, not as text.
  bool get voiceInput => meta['voice_input'] == true;
  double? get voiceSeconds => (meta['seconds'] is num) ? (meta['seconds'] as num).toDouble() : null;
  /// The language the backend understood a voice request in ("ar", "en", "fr"), when known.
  String? get voiceLanguage => (meta['language'] is String && (meta['language'] as String).isNotEmpty) ? meta['language'] as String : null;
  bool get isVoice => meta['voice'] == true;
  bool get simulated => meta['simulated'] == true;
  bool get isError => meta['error'] == true;
  List<String> get used => List<String>.from(meta['used'] ?? const []);
  /// The id the app gave this turn when it sent it (surgeon messages only). A retry of the same turn reuses it, so the
  /// backend can tell it already has the message and does not act twice.
  String? get clientId => meta['client_id'] is String ? meta['client_id'] as String : null;

  /// The Telegram chat a received message (or a relay) is from, as the backend names it.
  String? get chat => meta['chat'] is String && (meta['chat'] as String).trim().isNotEmpty ? meta['chat'] as String : null;

  /// Who sent a received message: the matching contact, else the chat's name.
  String get senderName => contactName ?? chat ?? 'Contact';

  /// The assistant saying, in your language, what someone just wrote to your Telegram (spoken by itself when
  /// "Speak replies" is on).
  bool get isRelay => role == 'assistant' && meta['relay'] == true;

  /// The assistant telling you something by itself: a scheduled message went out, a reminder is due, the answer to a
  /// scheduled request.
  bool get isNotice => role == 'assistant' && meta['notice'] == true;

  /// Read aloud by itself when it arrives (see RelayQueue): what someone wrote, or a notice.
  bool get speaksByItself => isRelay || isNotice;
}

/// Something the assistant saved for later (menu > Saved notes).
class Memory {
  final String id, about, text;
  final DateTime createdAt;
  Memory.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        about = j['about'] ?? '',
        text = j['text'],
        createdAt = _date(j['created_at']);
}

/// Something scheduled (Calendar tab): a message, a reminder, or a request to the assistant.
class ScheduledItem {
  final String id, kind, text, repeat, status, format;
  final String? chatId, recipientName, lastResult;
  final DateTime runAt; // local time: the next time it runs
  final DateTime? lastRunAt;
  final int runs;
  ScheduledItem.fromJson(Map<String, dynamic> j)
      : id = j['id'],
        kind = j['kind'] ?? 'message',
        text = j['text'] ?? '',
        repeat = j['repeat'] ?? 'none',
        status = j['status'] ?? 'pending',
        format = j['format'] ?? 'text',
        chatId = j['chat_id'],
        recipientName = j['recipient_name'],
        lastResult = j['last_result'],
        runAt = _date(j['run_at']),
        lastRunAt = j['last_run_at'] == null ? null : _date(j['last_run_at']),
        runs = (j['runs'] as num?)?.toInt() ?? 0;

  bool get isMessage => kind == 'message';
  bool get isReminder => kind == 'reminder';
  bool get isAgent => kind == 'agent';
  bool get repeats => repeat != 'none';
  bool get isPending => status == 'pending' || status == 'running';

  /// "Hesam Jafari", "Reminder", "Assistant".
  String get title => isMessage ? (recipientName ?? 'Message') : isReminder ? 'Reminder' : 'Ask the assistant';

  static const repeatNames = {'none': 'Does not repeat', 'daily': 'Every day', 'weekdays': 'Every weekday', 'weekly': 'Every week', 'monthly': 'Every month'};
  String get repeatName => repeatNames[repeat] ?? repeat;
}
