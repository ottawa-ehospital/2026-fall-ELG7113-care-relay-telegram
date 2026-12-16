import 'dart:async';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:shared_preferences/shared_preferences.dart';

import '../config.dart';
import '../models/models.dart';
import '../theme.dart';
import 'api_client.dart';
import 'relay_queue.dart';

/// App-wide state: the conversation, refreshed by a polling loop so Telegram replies appear by themselves (and what
/// people write is read aloud as it arrives, see [RelayQueue]).
class AppState extends ChangeNotifier {
  ApiClient? api;
  AppStatus? status;
  List<ChatMessage> messages = [];
  List<Contact> contacts = [];
  String? pending; // what the surgeon just said, shown while the assistant works on it
  double? pendingVoiceSeconds; // set while a recorded voice message is with the assistant
  Timer? _timer;
  int _tick = 0;
  bool _polling = false;

  bool starting = true; // connecting to the built-in backend at launch
  bool get connected => api != null;
  bool get thinking => pending != null;
  bool get pendingIsVoice => pendingVoiceSeconds != null;

  /// True while the composer is capturing a voice message. Nothing is played then: playing a reply would switch the
  /// iOS audio session to playback, which has no microphone, and the take would lose its input.
  bool get recording => _recording;
  bool _recording = false;
  set recording(bool on) {
    if (on == _recording) return;
    _recording = on;
    if (on) stopPlayback(); // never record the assistant's own voice
    notifyListeners();
  }

  // ---- spoken replies
  /// Speak the assistant's answer after a voice message, and what people write to your Telegram as it arrives (header
  /// menu "Speak replies").
  bool speakReplies = true;
  String? playingId; // the assistant message being spoken (or fetched to be spoken)
  AudioPlayer? _player; // created on first use
  StreamSubscription<void>? _playerDone;
  int _playToken = 0;
  final Map<String, Uint8List> _speechCache = {};

  // ---- incoming messages read aloud as they arrive
  final relayQueue = RelayQueue();
  AppLifecycleState? _lifecycle; // null until the platform reports one: counts as in front

  /// Whether the app is on screen. Nothing is read aloud by itself otherwise.
  bool get foreground => _lifecycle == null || _lifecycle == AppLifecycleState.resumed;

  /// Set while the app is (or was, until the next poll after coming back) off screen: what arrived meanwhile is shown,
  /// not read out all at once on return.
  bool _away = false;
  int _resumes = 0; // counts returns to the foreground, so a poll started before one is not mistaken for a fresh one

  /// Bumped by every action that replaces the conversation (a turn, new conversation, disconnect...): a poll that
  /// was already on its way then brings an outdated list and is thrown away.
  int _gen = 0;

  /// From the app's lifecycle listener (main.dart).
  void setLifecycle(AppLifecycleState state) {
    final wasForeground = foreground;
    _lifecycle = state;
    if (!foreground) {
      relayQueue.clear(); // not read out later, all at once, when you come back
      if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
        // really left (not just Control Center or a call banner over the app, which is "inactive" and keeps polling)
        _away = true;
        stopPlayback(); // iOS stops the audio anyway; without this the app would come back "still playing"
      }
    } else if (!wasForeground) {
      _resumes++;
      // A call or Siri (the app only "inactive") pauses the player without a completion event: clear what is shown
      // as playing, so the read-aloud buttons and the next incoming messages work again.
      if (playingId != null && _player?.state != PlayerState.playing) {
        playingId = null;
        notifyListeners();
      }
    }
  }

  // ---- navigation and look
  /// The open tab: 0 Assistant, 1 Chats, 2 Calendar, 3 Insights, 4 Settings.
  int tab = 0;
  void goTo(int index) {
    if (index == tab) return;
    tab = index;
    notifyListeners();
  }

  /// The colour palette (Settings > Appearance), kept on the phone.
  Palette palette = Palette.midnight;
  Future<void> setPalette(Palette p) async {
    palette = p;
    AppColors.current = p;
    notifyListeners();
    try {
      (await SharedPreferences.getInstance()).setString('palette', p.id);
    } catch (_) {}
  }

  /// The "Get started" card on the Assistant tab, until it is closed.
  bool showGuide = true;
  Future<void> dismissGuide() async {
    showGuide = false;
    notifyListeners();
    try {
      (await SharedPreferences.getInstance()).setBool('guideDismissed', true);
    } catch (_) {}
  }

  Future<void> restoreGuide() async {
    showGuide = true;
    notifyListeners();
    try {
      (await SharedPreferences.getInstance()).setBool('guideDismissed', false);
    } catch (_) {}
  }

  /// Text another screen wants in the assistant's input box (a "Try it" example, "Ask about this chat"...).
  /// The composer takes it (and clears it) when it builds.
  String? draft;

  /// The Telegram chat the next request is about (set from a chat in the Chats tab): sent along, so "reply to him",
  /// "summarize this" or a voice message refer to that chat. Shown above the input box until cleared.
  ChatContext? chatContext;

  /// Open the Assistant tab with [text] in the input box, optionally about one chat.
  void prefill(String text, {ChatContext? context}) {
    draft = text;
    if (context != null) chatContext = context;
    tab = 0;
    notifyListeners();
  }

  void setChatContext(ChatContext? c) {
    chatContext = c;
    notifyListeners();
  }

  // ---- Chats tab: your Telegram chats (refreshed every 30 s while connected, and when pulled down)
  List<TgChat>? chats;
  String? chatsError;
  bool loadingChats = false;

  /// Chats with unread messages (the badge on the Chats tab). Channels do not count.
  int get unreadChats => (chats ?? const <TgChat>[]).where((c) => c.unread > 0 && c.kind != 'channel').length;

  Future<void> loadChats({bool quiet = false}) async {
    final a = api;
    if (a == null || loadingChats) return;
    loadingChats = true;
    if (!quiet) notifyListeners();
    try {
      chats = await a.chats();
      chatsError = null;
    } catch (e) {
      chatsError = '$e';
    } finally {
      loadingChats = false;
      notifyListeners();
    }
  }

  /// Reply in a chat yourself (text, or a voice note read by text-to-speech). Returns what happened, in words.
  Future<String> replyInChat(TgChat chat, String text, {String format = 'text'}) async {
    final (ok, detail) = await api!.sendToChat(chat.chatId, text, format: format);
    if (!ok) throw Exception(detail);
    unawaited(loadChats(quiet: true));
    return detail;
  }

  /// Whether a new incoming message may be read aloud right now.
  bool get canSpeakRelays =>
      api != null && speakReplies && status?.voice == true && foreground && !recording && !thinking;

  /// Short notices for the screen (e.g. a reply could not be played). Never an exception into the UI.
  final _notices = StreamController<String>.broadcast();
  Stream<String> get notices => _notices.stream;

  /// At launch: connect to the built-in backend with the built-in access code (config.dart), no questions.
  /// Only if that fails (e.g. no internet) does the connect screen appear, already filled in, to try again.
  Future<void> loadSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      speakReplies = prefs.getBool('speakReplies') ?? true;
      showGuide = !(prefs.getBool('guideDismissed') ?? false);
      palette = Palette.byId(prefs.getString('palette'));
      AppColors.current = palette;
      notifyListeners();
    } catch (_) {}
    try {
      await connect(kBackendUrl, kAccessCode);
    } catch (_) {
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  String? _userId;

  /// This install's private user id: made once (random), kept on the phone, sent with every request. It is what keeps
  /// each person's conversation and Telegram login separate from everyone else's on the same backend.
  Future<String> _myUserId() async {
    if (_userId != null) return _userId!;
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString('userId');
      if (id == null || id.length < 32) {
        final rnd = Random.secure();
        id = List.generate(32, (_) => chars[rnd.nextInt(chars.length)]).join();
        await prefs.setString('userId', id);
      }
      return _userId = id;
    } catch (_) {
      // storage unavailable: a fresh id for this run only (the conversation starts empty next time)
      final rnd = Random.secure();
      return _userId = List.generate(32, (_) => chars[rnd.nextInt(chars.length)]).join();
    }
  }

  Future<void> connect(String baseUrl, String accessCode) async {
    final client = ApiClient(baseUrl.trim().replaceAll(RegExp(r'/+$'), ''), accessCode: accessCode.trim(), userId: await _myUserId());
    await client.health();
    status = await client.status(); // fails with "Wrong or missing access code" before we count as connected
    api = client;
    messages = await client.conversation();
    relayQueue
      ..reset()
      ..markSeen(messages); // what is already there was heard: only what arrives from now on is read aloud
    contacts = await client.contacts();
    notifyListeners();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
  }

  void disconnect() {
    _gen++;
    _timer?.cancel();
    stopPlayback();
    relayQueue.reset();
    api = null;
    notifyListeners();
  }

  Future<void> _poll() async {
    final a = api;
    if (a == null || _polling || thinking) return;
    _polling = true;
    _tick++;
    final gen = _gen, resumes = _resumes, startedInFront = foreground;
    try {
      final got = await a.conversation();
      if (gen != _gen || thinking || !identical(a, api)) return; // outdated: a turn or a reset happened meanwhile
      messages = got;
      _offerOrSkip(fresh: startedInFront && resumes == _resumes);
      if (_tick % 5 == 0) status = await a.status();
      if (_tick % 15 == 0 && status?.telegramConnected == true) unawaited(loadChats(quiet: true)); // the Chats badge
      notifyListeners();
    } catch (_) {
      // a missed poll is retried in two seconds
    } finally {
      _polling = false;
    }
  }

  /// After a poll: new incoming messages are read aloud; but the first poll made entirely after coming back to the
  /// app only marks what arrived while away as seen (it stays in the conversation to read). [fresh]: the poll started
  /// in the foreground, after the latest return.
  void _offerOrSkip({required bool fresh}) {
    if (!_away) {
      _takeRelays();
    } else if (fresh && foreground) {
      relayQueue.markSeen(messages);
      _away = false;
    }
  }

  // ---- actions (errors are thrown to the calling widget, which shows them)

  /// What polling does each time; for tests.
  @visibleForTesting
  Future<void> pollNow() => _poll();

  /// New incoming-message summaries in [messages] are queued to be read aloud (or skipped, when that is not allowed now).
  void _takeRelays() {
    if (relayQueue.offer(messages, canSpeak: canSpeakRelays).isNotEmpty) _speakNextRelay();
  }

  /// Read the next waiting incoming message aloud, unless something is playing (it goes on when that ends).
  void _speakNextRelay() {
    if (playingId != null) return;
    final id = relayQueue.next(canSpeak: canSpeakRelays);
    if (id != null) unawaited(playMessage(id));
  }

  /// A spoken message ended: on to the next waiting one.
  @visibleForTesting
  void playbackCompleted() {
    playingId = null;
    notifyListeners();
    _speakNextRelay();
  }

  Future<void> say(String text, {bool viaVoice = false, String? clientId}) async {
    _gen++;
    pending = text;
    notifyListeners();
    try {
      messages = await api!.say(text, viaVoice: viaVoice, clientId: clientId, context: chatContext);
      relayQueue.markSeen(messages); // came in while the turn was pending: shown, not read out
    } finally {
      pending = null;
      notifyListeners();
    }
  }

  /// Say it by voice: the recording (WAV) goes to the backend, which transcribes it in whatever language it is in and
  /// acts on it. The transcript is not shown, only "Voice message 0:07". Afterwards the answer is spoken if wanted.
  Future<void> sayVoice(Uint8List wav, double seconds, {String? clientId}) async {
    stopPlayback();
    _gen++;
    pending = '';
    pendingVoiceSeconds = seconds;
    notifyListeners();
    try {
      messages = await api!.sayVoice(wav, seconds: seconds, clientId: clientId, context: chatContext);
      relayQueue.markSeen(messages); // came in while the turn was pending: shown, not read out
    } finally {
      pending = null;
      pendingVoiceSeconds = null;
      notifyListeners();
    }
    if (speakReplies && status?.voice == true) {
      final replies = messages.where((m) => m.role == 'assistant' && !m.isRelay); // the answer to this turn
      if (replies.isNotEmpty) unawaited(playMessage(replies.last.id));
    }
  }

  /// A fresh id for one turn (one recording or one typed message). Reused when that same turn is tried again.
  static String newClientId() {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    final rnd = Random.secure();
    return List.generate(32, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  /// Whether the backend has the turn sent with [clientId] (its surgeon message is in the conversation).
  bool hasTurn(String clientId) => messages.any((m) => m.role == 'surgeon' && m.clientId == clientId);

  /// After a send failed on the phone's side (timeout, dropped connection), the backend may still have got it and be
  /// working on it. Re-read the conversation and say whether the turn is there. False when it cannot be checked.
  Future<bool> checkTurnArrived(String clientId) async {
    final a = api;
    if (a == null) return false;
    final gen = _gen;
    try {
      final got = await a.conversation();
      if (gen != _gen || !identical(a, api)) {
        return got.any((m) => m.role == 'surgeon' && m.clientId == clientId); // outdated for the screen, still an answer
      }
      messages = got;
      _offerOrSkip(fresh: foreground);
      notifyListeners();
    } catch (_) {
      return false;
    }
    return hasTurn(clientId);
  }

  Future<void> setSpeakReplies(bool on) async {
    speakReplies = on;
    if (!on) stopPlayback();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('speakReplies', on);
    } catch (_) {}
  }

  /// Speak an assistant message aloud (TTS from the backend). Failures become a notice, never an exception.
  Future<void> playMessage(String id) async {
    final a = api;
    if (a == null || recording) return; // never during a recording (see [recording])
    final token = ++_playToken;
    playingId = id;
    notifyListeners();
    try {
      final player = _player ??= _newPlayer();
      await player.stop();
      var bytes = _speechCache[id];
      if (bytes == null) {
        bytes = await a.speech(id);
        _speechCache[id] = bytes;
        if (_speechCache.length > 16) _speechCache.remove(_speechCache.keys.first);
      }
      // something else was asked for meanwhile, or a recording started: then the audio session must stay as it is
      if (token != _playToken || recording) return;
      // after recording, iOS may have left the audio session in record mode: play through the speaker again
      try {
        await AudioPlayer.global.setAudioContext(AudioContextConfig().build());
      } catch (_) {}
      // a recording started meanwhile (it set the session up for recording after this, so leave it be), or the app
      // went to the background while the audio was being fetched: do not start playing there
      if (token != _playToken || recording || !foreground) {
        if (token == _playToken) {
          playingId = null;
          notifyListeners();
        }
        return;
      }
      await player.play(BytesSource(bytes, mimeType: 'audio/mpeg'));
      if (token != _playToken) await _quietStop(player); // stopped while it was starting
    } catch (e) {
      if (token == _playToken) {
        playingId = null;
        relayQueue.clear(); // one notice is enough: the rest stay in the conversation to read
        notifyListeners();
        _notices.add('Could not play the reply: $e');
      }
    }
  }

  AudioPlayer _newPlayer() {
    final p = AudioPlayer();
    _playerDone = p.onPlayerComplete.listen((_) => playbackCompleted());
    return p;
  }

  /// Stop what is being read aloud, and drop the incoming messages waiting to be read (recording, stop, speak off...).
  void stopPlayback() {
    relayQueue.clear();
    _playToken++;
    final wasPlaying = playingId != null;
    playingId = null;
    final p = _player;
    if (p != null) unawaited(_quietStop(p));
    if (wasPlaying) notifyListeners();
  }

  static Future<void> _quietStop(AudioPlayer p) async {
    try {
      await p.stop();
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    _playerDone?.cancel();
    _player?.dispose();
    _notices.close();
    super.dispose();
  }

  Future<void> newConversation() async {
    _gen++; // a poll already on its way would bring the old conversation back
    await api!.clearConversation();
    _gen++;
    stopPlayback();
    relayQueue.clear(); // ids never come back, so what was seen stays seen
    messages = [];
    notifyListeners();
  }

  /// After Connect Telegram or log out: show the new state in the header right away.
  Future<void> refreshStatus() async {
    _gen++;
    status = await api!.status();
    contacts = await api!.contacts();
    messages = await api!.conversation(); // empty again after logging out
    relayQueue.markSeen(messages); // connecting Telegram: what is there already is not read out
    notifyListeners();
  }

  /// Re-read the contact list of the connected Telegram account.
  Future<int> syncContacts() async {
    final out = await api!.syncContacts();
    contacts = await api!.contacts();
    notifyListeners();
    return (out['total_contacts'] as num).toInt();
  }
}
