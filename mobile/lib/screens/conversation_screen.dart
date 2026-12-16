import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/wav.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/telegram_dialog.dart';
import 'notes_tab.dart';

/// The whole app: one conversation with the assistant, which runs your Telegram account. Ask it anything about your
/// chats, or to message someone, by typing or by voice (Arabic, English or French), and it does it right away. It goes both ways:
/// whatever people write to your Telegram shows up here, and the assistant tells you (and says aloud, if "Speak
/// replies" is on) what they said; "answer him" goes to whoever wrote last. What is worth keeping it saves.
class ConversationScreen extends StatelessWidget {
  const ConversationScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final items = [...s.messages.reversed];
    return Column(children: [
      const _Header(),
      if (s.status != null && !s.status!.llmReady)
        _Banner(
          color: AppColors.alarm,
          icon: Icons.key_off_outlined,
          text: 'The assistant has no ChatGPT key yet: add OPENAI_API_KEY on the backend and restart it.',
        ),
      if (s.status != null && !s.status!.telegramConnected)
        _Banner(
          color: AppColors.warn,
          icon: Icons.link_off,
          text: 'Telegram is not connected: the assistant cannot read or send messages yet.',
          action: TextButton(onPressed: () => showTelegramDialog(context), child: const Text('Connect')),
        ),
      Expanded(
        child: s.messages.isEmpty && !s.thinking
            ? const _Welcome()
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: ListView(reverse: true, padding: const EdgeInsets.all(16), children: [
                    if (s.thinking) ...[
                      const _Working(),
                      s.pendingIsVoice
                          ? _SurgeonBubble(text: '', at: DateTime.now(), voiceInput: true, seconds: s.pendingVoiceSeconds)
                          : _SurgeonBubble(text: s.pending!, at: DateTime.now()),
                    ],
                    for (final m in items) _bubble(m),
                  ]),
                ),
              ),
      ),
      const _Composer(),
    ]);
  }

  Widget _bubble(ChatMessage m) => switch (m.role) {
        'surgeon' => _SurgeonBubble(text: m.content, at: m.createdAt, voice: m.viaVoice, voiceInput: m.voiceInput, seconds: m.voiceSeconds, language: m.voiceLanguage),
        'sent' => _SentCard(m: m),
        'received' => _ReceivedBubble(m: m),
        _ => _AssistantBubble(m: m),
      };
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final st = s.status;
    final connected = st?.telegramConnected == true;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
      decoration: BoxDecoration(color: AppColors.bg, border: Border(bottom: BorderSide(color: AppColors.border))),
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(colors: [AppColors.accent, AppColors.srcAi], begin: Alignment.topLeft, end: Alignment.bottomRight),
          ),
          child: Icon(Icons.auto_awesome, color: AppColors.onAccent, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('AI assistant', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 17, color: AppColors.text)),
            const SizedBox(height: 2),
            Row(children: [
              StatusDot(connected ? AppColors.ok : AppColors.warn, size: 7),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  connected ? 'Telegram · ${st?.telegramAccount ?? 'connected'}' : 'Telegram not connected',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ),
            ]),
          ]),
        ),
        if (st?.voice == true)
          IconButton(
            tooltip: s.speakReplies ? 'Speak replies: on' : 'Speak replies: off',
            onPressed: () => s.setSpeakReplies(!s.speakReplies),
            icon: Icon(s.speakReplies ? Icons.record_voice_over : Icons.voice_over_off, color: s.speakReplies ? AppColors.accent : AppColors.muted),
          ),
        PopupMenuButton<String>(
          tooltip: 'More',
          icon: Icon(Icons.more_vert, color: AppColors.muted),
          onSelected: (v) async {
            if (v == 'new') {
              final ok = await confirm(context, 'Start a new conversation?', 'This clears the conversation here. Your Telegram chats and saved notes stay.');
              if (ok && context.mounted) await runAction(context, s.newConversation, done: 'New conversation started');
            } else if (v == 'chats') {
              s.goTo(1);
            } else if (v == 'notes') {
              await openNotes(context);
            } else if (v == 'calendar') {
              s.goTo(2);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'chats', child: ListTile(leading: Icon(Icons.forum_outlined), title: Text('Open Chats'), dense: true)),
            PopupMenuItem(value: 'calendar', child: ListTile(leading: Icon(Icons.calendar_month_outlined), title: Text('Calendar'), dense: true)),
            PopupMenuItem(value: 'notes', child: ListTile(leading: Icon(Icons.bookmark_outline), title: Text('Saved notes'), dense: true)),
            PopupMenuItem(value: 'new', child: ListTile(leading: Icon(Icons.restart_alt), title: Text('New conversation'), dense: true)),
          ],
        ),
      ]),
    );
  }
}

/// A one-line notice under the header (missing key, Telegram not connected).
class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.icon, required this.text, this.action});
  final Color color;
  final IconData icon;
  final String text;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
        padding: EdgeInsets.fromLTRB(12, 8, action == null ? 12 : 4, 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Row(children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: AppColors.text))),
          if (action != null) action!,
        ]),
      );
}

// ------------------------------------------------------------------ bubbles

class _Row extends StatelessWidget {
  const _Row({required this.right, required this.child});
  final bool right;
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Align(
          alignment: right ? Alignment.centerRight : Alignment.centerLeft,
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 620), child: child),
        ),
      );
}

Widget _meta(List<Widget> items) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: items),
    );

Widget _time(DateTime t) => Text(hm(t), style: TextStyle(fontSize: 11, color: AppColors.muted));

BoxDecoration _box(Color c, {double alpha = 0.12}) =>
    BoxDecoration(color: c.withValues(alpha: alpha), borderRadius: BorderRadius.circular(18), border: Border.all(color: c.withValues(alpha: 0.32)));

class _SurgeonBubble extends StatelessWidget {
  const _SurgeonBubble({required this.text, required this.at, this.voice = false, this.voiceInput = false, this.seconds, this.language});
  final String text;
  final DateTime at;
  final bool voice;
  final bool voiceInput; // recorded in the app: shown as a voice chip, never as its transcript
  final double? seconds;
  final String? language; // what the backend heard it as ("ar"), when known
  @override
  Widget build(BuildContext context) => _Row(
        right: true,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: _box(AppColors.srcSurgeonA, alpha: 0.16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            _meta([
              if (voice && !voiceInput) Icon(Icons.mic, size: 13, color: AppColors.muted),
              Text('You', style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
              _time(at),
            ]),
            if (voiceInput)
              VoiceChip(seconds: seconds, language: language)
            else
              SelectableText(text, style: const TextStyle(fontSize: 14.5, height: 1.4)),
          ]),
        ),
      );
}

/// "Voice message 0:07 · العربية": what you said by voice, and the language it was understood in. The transcript stays
/// with the assistant.
class VoiceChip extends StatelessWidget {
  const VoiceChip({super.key, this.seconds, this.language});
  final double? seconds;
  final String? language;

  /// Each language in its own name, so the speaker recognises it.
  static const languageNames = {'ar': 'العربية', 'en': 'English', 'fr': 'Français'};
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(color: AppColors.srcSurgeonA.withValues(alpha: 0.25), shape: BoxShape.circle),
          child: Icon(Icons.mic, size: 16, color: AppColors.srcSurgeonA),
        ),
        const SizedBox(width: 8),
        const Text('Voice message', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w500)),
        if (seconds != null) ...[
          const SizedBox(width: 8),
          Text(mss(seconds!), style: TextStyle(fontSize: 13, color: AppColors.muted, fontFeatures: [FontFeature.tabularFigures()])),
        ],
        if (language != null) ...[
          const SizedBox(width: 8),
          Text('· ${languageNames[language] ?? language!.toUpperCase()}', style: TextStyle(fontSize: 13, color: AppColors.muted)),
        ],
      ]);
}

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({required this.m});
  final ChatMessage m;
  static const _labels = {'telegram': 'Telegram', 'memory': 'saved notes'};
  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final canSpeak = s.status?.voice == true;
    final playing = s.playingId == m.id;
    return _Row(
      right: false,
      child: Container(
        padding: EdgeInsets.fromLTRB(12, canSpeak ? 4 : 12, canSpeak ? 4 : 12, 12),
        decoration: _box(m.isError ? AppColors.alarm : AppColors.srcAi),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: canSpeak ? 8 : 0),
                child: _meta([
                  // what someone just wrote to your Telegram, told by the assistant
                  if (m.isNotice) ...[
                    Icon(Icons.alarm, size: 13, color: AppColors.warn),
                    Text('Scheduled', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.text)),
                  ] else if (m.isRelay) ...[
                    Icon(Icons.mark_chat_unread_outlined, size: 13, color: AppColors.srcAi),
                    Text('Message from ${m.chat ?? m.contactName ?? 'a contact'}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                  ] else ...[
                    Icon(Icons.auto_awesome, size: 13, color: AppColors.srcAi),
                    Text('Assistant', style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
                  ],
                  _time(m.createdAt),
                  if (m.used.isNotEmpty) Text('· used ${m.used.map((u) => _labels[u] ?? u).join(', ')}', style: TextStyle(fontSize: 11, color: AppColors.muted)),
                ]),
              ),
            ),
            if (canSpeak)
              IconButton(
                tooltip: playing ? 'Stop' : 'Read aloud',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                color: playing ? AppColors.accent : AppColors.muted,
                // nothing is read aloud during a recording: it would take the microphone from the take on iOS
                onPressed: playing ? s.stopPlayback : (s.recording ? null : () => s.playMessage(m.id)),
                icon: Icon(playing ? Icons.stop_circle_outlined : Icons.volume_up_outlined),
              ),
          ]),
          Padding(
            padding: EdgeInsets.only(right: canSpeak ? 8 : 0),
            child: SelectableText(m.content, style: const TextStyle(fontSize: 14.5, height: 1.4)),
          ),
        ]),
      ),
    );
  }
}

class _SentCard extends StatelessWidget {
  const _SentCard({required this.m});
  final ChatMessage m;
  @override
  Widget build(BuildContext context) => _Row(
        right: true,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: _box(AppColors.accent),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _meta([
              Icon(Icons.send, size: 13, color: AppColors.accent),
              Text('Sent to ${m.contactName ?? 'contact'} from your Telegram', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              if (m.isVoice) Text('+ voice note', style: TextStyle(fontSize: 11, color: AppColors.accent)),
              _time(m.createdAt),
            ]),
            SelectableText(m.content, style: const TextStyle(fontSize: 14, height: 1.4)),
            if (m.simulated)
              Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Not delivered: Telegram is not set up, the message was only logged', style: TextStyle(fontSize: 11, color: AppColors.warn)),
              ),
          ]),
        ),
      );
}

class _ReceivedBubble extends StatelessWidget {
  const _ReceivedBubble({required this.m});
  final ChatMessage m;
  @override
  Widget build(BuildContext context) => _Row(
        right: false,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: _box(AppColors.srcSurgeonB),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _meta([
              Icon(Icons.person_pin_outlined, size: 13, color: AppColors.srcSurgeonB),
              Text('${m.senderName} · Telegram', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
              if (m.isVoice) Text('voice message, transcribed', style: TextStyle(fontSize: 11, color: AppColors.muted)),
              _time(m.createdAt),
            ]),
            SelectableText(m.content, style: const TextStyle(fontSize: 14.5, height: 1.4)),
          ]),
        ),
      );
}

class _Working extends StatelessWidget {
  const _Working();
  @override
  Widget build(BuildContext context) => _Row(
        right: false,
        child: Padding(
          padding: EdgeInsets.all(8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            SizedBox(width: 8),
            Text('Assistant is working…', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
          ]),
        ),
      );
}

/// The empty conversation: a short welcome, a "Get started" checklist, and what you can ask, each with a "Try" button.
class _Welcome extends StatelessWidget {
  const _Welcome();

  static const _ideas = [
    (Icons.mark_chat_unread_outlined, 'Catch up', 'What did I miss today?'),
    (Icons.record_voice_over_outlined, 'Voice note in another language', 'Tell NAME in English that I am running late, as a voice message'),
    (Icons.hearing_outlined, 'What did someone say?', 'NAME just wrote to me, what did they say?'),
    (Icons.groups_outlined, 'Message several people', 'Ask NAME and NAME whether the meeting at 5 works'),
    (Icons.bookmark_add_outlined, 'Remember something', 'Remember that the OR meeting moved to Thursday 8 am'),
  ];

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final st = s.status;
    final langs = (st?.voiceLanguages ?? const []).map((c) => languageNames[c] ?? c).join(' · ');
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 18, 16, 16), children: [
          Text('Hello${st?.telegramAccount != null ? ', ${st!.telegramAccount!.split(' ').first}' : ''} 👋',
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: AppColors.text)),
          const SizedBox(height: 6),
          Text('I run your Telegram for you. Speak or type, and I read, reply, translate and tell you what people say.',
              style: TextStyle(fontSize: 14.5, height: 1.4, color: AppColors.muted)),
          if (langs.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final c in st!.voiceLanguages)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                  child: Text('🎙 ${languageNames[c] ?? c}', style: TextStyle(fontSize: 12.5, color: AppColors.accent)),
                ),
            ]),
          ],
          if (s.showGuide) ...[const SizedBox(height: 18), const _GetStarted()],
          const SizedBox(height: 18),
          Text('Try asking', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AppColors.muted, letterSpacing: 0.4)),
          const SizedBox(height: 8),
          for (final (icon, title, example) in _ideas)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: AppColors.surface,
                borderRadius: BorderRadius.circular(14),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => s.prefill(example),
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
                    child: Row(children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(color: AppColors.srcAi.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
                        child: Icon(icon, size: 18, color: AppColors.srcAi),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(title, style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text)),
                          const SizedBox(height: 2),
                          Text('“${example.replaceAll('NAME', '…')}”', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
                        ]),
                      ),
                      Icon(Icons.north_west, size: 16, color: AppColors.muted),
                    ]),
                  ),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// First steps, ticked off as they are done. Closed with the X (and not shown again).
class _GetStarted extends StatelessWidget {
  const _GetStarted();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final connected = s.status?.telegramConnected == true;
    final spoke = s.messages.any((m) => m.voiceInput);
    final asked = s.messages.any((m) => m.role == 'surgeon');
    Widget step(bool done, String title, String hint, {VoidCallback? onTap, String? action}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(done ? Icons.check_circle : Icons.radio_button_unchecked, size: 22, color: done ? AppColors.ok : AppColors.muted),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title,
                    style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: done ? AppColors.muted : AppColors.text,
                        decoration: done ? TextDecoration.lineThrough : null)),
                Text(hint, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              ]),
            ),
            if (!done && onTap != null) TextButton(onPressed: onTap, child: Text(action ?? 'Go')),
          ]),
        );
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: [AppColors.accent.withValues(alpha: 0.16), AppColors.srcAi.withValues(alpha: 0.10)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.flag_outlined, size: 18, color: AppColors.accent),
          const SizedBox(width: 8),
          Expanded(child: Text('Get started', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: AppColors.text))),
          IconButton(tooltip: 'Close', visualDensity: VisualDensity.compact, onPressed: s.dismissGuide, icon: Icon(Icons.close, size: 18, color: AppColors.muted)),
        ]),
        step(connected, '1. Connect your Telegram', 'So I can read and send for you', onTap: () => showTelegramDialog(context), action: 'Connect'),
        step(spoke, '2. Say something with the mic', 'Arabic, English or French: I work out which'),
        step(asked, '3. Ask what is new', 'I read your unread chats and sum them up', onTap: () => s.prefill('What is new on my Telegram?'), action: 'Try'),
        step(false, '4. Browse your chats', 'Open a chat, reply, or ask me about it', onTap: () => s.goTo(1), action: 'Open'),
      ]),
    );
  }
}

// ------------------------------------------------------------------ composer: type, or record your voice

class _Composer extends StatefulWidget {
  const _Composer();
  @override
  State<_Composer> createState() => _ComposerState();
}

/// One thing the surgeon said (typed or recorded), with the id it is sent under. "Try again" sends the same turn with
/// the same id, so if the backend already has it, it does not act a second time.
class _Turn {
  _Turn.text(String this.text)
      : id = AppState.newClientId(),
        wav = null,
        seconds = null;
  _Turn.voice(Uint8List this.wav, double this.seconds)
      : id = AppState.newClientId(),
        text = null;
  final String id;
  final String? text;
  final Uint8List? wav;
  final double? seconds;
  bool get isVoice => wav != null;
}

/// Where a take stands: capturing, paused (by the phone or because you left the app), at the 2-minute limit, or
/// stopped by the phone. Only [live] captures; the others wait for you to send or discard (never sent by themselves).
enum _Take { live, paused, capped, ended }

/// Typing works as always. The mic records real audio (16 kHz mono PCM, wrapped as WAV) that the backend transcribes
/// in whatever language it is in; the phone's own speech recognition is not used.
class _ComposerState extends State<_Composer> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final _text = TextEditingController();
  final _focus = FocusNode();
  static const _name = 'NAME';

  /// Quick actions above the input box: (label, what goes in the box). One tap fills it in; NAME is selected.
  static const _quick = [
    ('Unread messages', 'Any unread messages?'),
    ('What did I miss?', 'What did I miss today? Sum it up.'),
    ('Reply to the last one', 'Reply to the last person who wrote: '),
    ('Translate the last message', 'Translate the last message I received into English'),
    ('Voice note to…', 'Send $_name a voice message: '),
    ('Schedule a message', 'Tomorrow at 9 am send $_name: '),
    ('Remind me', 'Remind me at 5 pm to '),
    ('Who did I talk to?', 'Who are the last 10 people I talked to?'),
  ];
  static const _aboutChat = [
    ('Summarize this chat', 'Summarize this chat'),
    ('What did they say last?', 'What did they say in their last messages?'),
    ('Reply by voice', 'Reply to them by voice: '),
    ('Translate', 'Translate their last message into English'),
  ];

  late final AppState _app;

  // ---- recording
  static const _rate = 16000;
  static const _maxRecording = Duration(minutes: 2);
  /// Interruptions (a call, Siri) pause the take and resume it when they end; a lost input (AirPods gone) moves the
  /// take to the phone's own mic instead of pausing it for good.
  static const _recordConfig = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: _rate,
    numChannels: 1,
    audioInterruption: AudioInterruptionMode.pauseResume,
    audioRouteChange: AudioRouteChangeMode.follow,
  );
  AudioRecorder? _recorder; // created on first use
  StreamSubscription<Uint8List>? _chunks;
  StreamSubscription<RecordState>? _stateSub;
  StreamSubscription<RecordStop>? _stopSub;
  BytesBuilder? _pcm;
  Completer<void>? _streamDone;
  final _clock = Stopwatch(); // what the bar shows; runs only while the take captures
  Timer? _ticker;
  bool _recording = false, _starting = false, _sending = false;
  bool _ending = false; // we are stopping or discarding the take ourselves: its stop is not "stopped by the phone"
  _Take _take = _Take.live;
  String? _takeNote; // shown in the bar when the take is not capturing
  late final AnimationController _pulse;
  StreamSubscription<String>? _notices;

  // ---- a turn that failed and can be tried again
  _Turn? _retry;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _retrySnack;

  @override
  void initState() {
    super.initState();
    _app = context.read<AppState>();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));
    _notices = _app.notices.listen(_snack);
    _app.addListener(_onAppChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app.removeListener(_onAppChanged);
    _ticker?.cancel();
    _chunks?.cancel();
    _stateSub?.cancel();
    _stopSub?.cancel();
    final r = _recorder;
    if (r != null) unawaited(r.dispose().catchError((Object _) {}));
    if (_app.recording) {
      final app = _app;
      scheduleMicrotask(() => app.recording = false); // not while the widget tree is being torn down
    }
    _pulse.dispose();
    _notices?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _snack(String m,
      {SnackBarAction? action, Duration duration = const Duration(seconds: 5)}) {
    if (!mounted) return null;
    return ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m), action: action, duration: duration, persist: false));
  }

  // ---------------------------------------------------------------- recording

  /// Leaving the app (or the system covering it: a call, Control Center) during a take pauses it. What was captured is
  /// kept for you to send, resume or discard when you are back. Paused by us, an interruption's end cannot resume it.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.inactive && state != AppLifecycleState.hidden && state != AppLifecycleState.paused) return;
    if (!_recording || _sending || _ending) return;
    if (_take != _Take.live && _take != _Take.paused) return;
    _setTake(_Take.paused, 'Paused: you left the app. Resume, send or discard.');
    final r = _recorder;
    if (r != null) unawaited(r.pause().catchError((Object _) {}));
  }

  Future<void> _startRecording() async {
    final s = _app;
    if (_recording || _starting || s.thinking) return;
    if (s.status?.voiceInput != true) {
      _snack('Voice messages are not available: the backend has no voice transcription (OpenAI key). Type instead.');
      return;
    }
    _starting = true;
    try {
      final r = _recorder ??= AudioRecorder();
      if (!await r.hasPermission()) {
        _snack('Microphone access is off. Allow the microphone for this app in Settings, then try again.');
        return;
      }
      if (!mounted) return;
      // Stops any reply being read aloud (do not record the assistant's own voice) and keeps playback off until the
      // take is over. record sets the iOS audio session to play-and-record on every start, whatever played before.
      s.recording = true;
      // listened before the start: the recorder only forwards state changes while someone listens
      _stateSub = r.onStateChanged().listen(_onRecordState, onError: (Object _) {});
      _stopSub = r.onStopped().listen(_onRecordStop);
      final stream = await r.startStream(_recordConfig);
      final pcm = BytesBuilder(copy: false);
      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
        _takeEnded(); // the stream ended without us stopping it: the phone ended the take
      }

      _pcm = pcm;
      _streamDone = done;
      _chunks = stream.listen(pcm.add, onDone: finish, onError: (Object _) => finish(), cancelOnError: false);
      _clock
        ..reset()
        ..start();
      _ticker = Timer.periodic(const Duration(milliseconds: 250), (_) => _tick());
      _take = _Take.live;
      _takeNote = null;
      _pulse.repeat(reverse: true);
      setState(() => _recording = true);
    } catch (e) {
      _snack('Could not start recording: $e');
      await _cancelRecording(force: true);
    } finally {
      _starting = false;
    }
  }

  void _tick() {
    if (!mounted || !_recording) return;
    // the limit counts audio actually captured, not time on the clock (a paused take does not use it up)
    if (_take == _Take.live && pcm16CapReached(_pcm?.length ?? 0, _maxRecording, sampleRate: _rate)) {
      _setTake(_Take.capped, '${mss(_maxRecording.inSeconds)} limit reached: send or discard');
      final r = _recorder;
      if (r != null) unawaited(r.pause().catchError((Object _) {}));
      return;
    }
    setState(() {});
  }

  void _setTake(_Take take, String? note) {
    if (!mounted) return;
    setState(() {
      _take = take;
      _takeNote = note;
    });
    if (take == _Take.live) {
      _clock.start();
      _pulse.repeat(reverse: true);
    } else {
      _clock.stop();
      _pulse
        ..stop()
        ..value = 0;
    }
  }

  void _onRecordState(RecordState st) {
    if (!mounted || !_recording || _ending) return;
    switch (st) {
      case RecordState.pause:
        // paused by the phone (a call, Siri, another app took the mic); it goes on by itself when that ends
        if (_take == _Take.live) _setTake(_Take.paused, 'Paused: the microphone is in use elsewhere. Wait, or send or discard.');
      case RecordState.record:
        if (_take == _Take.paused) _setTake(_Take.live, null);
      case RecordState.stop:
        _takeEnded();
    }
  }

  void _onRecordStop(RecordStop stop) {
    if (stop.reason != RecordStopReason.stop) _takeEnded();
  }

  /// The phone ended the take by itself. Keep what was captured and let the surgeon decide: never sent by itself.
  void _takeEnded() {
    if (!mounted || !_recording || _ending || _take == _Take.ended) return;
    _setTake(_Take.ended, 'Stopped by the phone: send what was recorded, or discard it');
    _snack('The recording was stopped by the phone. What was recorded is kept: send it or discard it.');
  }

  Future<void> _resumeRecording() async {
    if (!_recording || _take != _Take.paused || _sending) return;
    try {
      await _recorder?.resume(); // record sets the audio session up for recording again
      if (_recording && _take == _Take.paused) _setTake(_Take.live, null);
    } catch (e) {
      _snack('Could not resume the recording: $e');
    }
  }

  Future<void> _unsubscribeTake() async {
    final a = _stateSub, b = _stopSub;
    _stateSub = null;
    _stopSub = null;
    await a?.cancel();
    await b?.cancel();
  }

  void _clearRecording() {
    _ticker?.cancel();
    _ticker = null;
    _clock.stop();
    unawaited(_unsubscribeTake());
    _chunks = null;
    _pcm = null;
    _streamDone = null;
    _pulse.stop();
    _pulse.value = 0;
    _take = _Take.live;
    _takeNote = null;
    _app.recording = false;
    if (mounted) {
      setState(() => _recording = false);
    } else {
      _recording = false;
    }
  }

  /// Discard the recording.
  Future<void> _cancelRecording({bool force = false}) async {
    if (!_recording && !force) return;
    _ending = true;
    try {
      _ticker?.cancel();
      _clock.stop();
      await _unsubscribeTake();
      try {
        await _recorder?.cancel();
      } catch (_) {}
      await _chunks?.cancel();
      _clearRecording();
    } finally {
      _ending = false;
    }
  }

  /// Stop, collect the audio and send it to the assistant as a WAV file.
  Future<void> _sendRecording() async {
    if (!_recording || _sending) return;
    setState(() => _sending = true);
    _ending = true;
    try {
      _ticker?.cancel();
      _clock.stop();
      await _unsubscribeTake();
      try {
        await _recorder?.stop();
      } catch (_) {}
      try {
        await _streamDone?.future.timeout(const Duration(seconds: 1)); // let the last chunks arrive
      } catch (_) {}
      await _chunks?.cancel();
      var pcm = _pcm?.takeBytes() ?? Uint8List(0);
      final cap = pcm16Bytes(_maxRecording, sampleRate: _rate);
      if (pcm.length > cap) pcm = Uint8List.sublistView(pcm, 0, cap); // chunks that came in just after the limit
      _clearRecording();
      _ending = false;

      final seconds = pcm16Seconds(pcm.length, sampleRate: _rate);
      if (pcm.isEmpty) {
        _snack('No sound was recorded. Check the microphone and try again.');
        return;
      }
      if (seconds < 0.5) {
        _snack('Too short: say what you want, then tap send.');
        return;
      }
      await _deliver(_Turn.voice(pcm16ToWav(pcm, sampleRate: _rate), (seconds * 10).round() / 10));
    } finally {
      _ending = false;
      if (mounted) {
        setState(() => _sending = false);
      } else {
        _sending = false;
      }
    }
  }

  // ---------------------------------------------------------------- sending a turn (and trying it again)

  /// Send one turn. If it fails on the phone's side (it gave up waiting, the connection dropped), the backend may still
  /// have it and be working on it: look first, and only offer "Try again" when it does not have it. A retry reuses the
  /// turn's id, so even then the backend never acts twice.
  Future<void> _deliver(_Turn t) async {
    final s = _app;
    _dropRetry();
    try {
      if (t.isVoice) {
        await s.sayVoice(t.wav!, t.seconds!, clientId: t.id);
      } else {
        await s.say(t.text!, clientId: t.id);
      }
    } catch (e) {
      if (await s.checkTurnArrived(t.id)) {
        if (!t.isVoice && _text.text.trim() == t.text) _setText('');
        _snack('${t.isVoice ? 'Your voice message' : 'Your message'} reached the assistant. It may still be working on it: '
            'the answer will show up here.');
        return;
      }
      if (!t.isVoice && _text.text.trim().isEmpty) _setText(t.text!); // keep what the surgeon wrote
      if (!mounted) return;
      // shown on its own (so it can be closed again once a poll shows the turn did arrive), and only for a while
      ScaffoldMessenger.of(context).clearSnackBars();
      _retry = t;
      final ctrl = _snack(
        t.isVoice ? 'Could not send your voice message: $e' : 'Could not reach the assistant: $e',
        action: SnackBarAction(label: 'Try again', onPressed: () => _tryAgain(t)),
        duration: const Duration(seconds: 10),
      );
      _retrySnack = ctrl;
      ctrl?.closed.then((_) {
        if (_retrySnack == ctrl) _retrySnack = null;
      });
    }
  }

  void _tryAgain(_Turn t) {
    _retrySnack = null; // the action closes it
    if (!mounted || _app.thinking || _recording) return;
    if (_app.hasTurn(t.id)) {
      _retry = null;
      return;
    }
    if (!t.isVoice && _text.text.trim() == t.text) _setText('');
    _deliver(t);
  }

  /// No more "Try again" for the last failed turn (a new attempt started, or the backend turned out to have it).
  void _dropRetry() {
    _retry = null;
    final shown = _retrySnack != null; // still on screen: it is the first snack bar (the others were cleared for it)
    _retrySnack = null;
    if (shown && mounted) ScaffoldMessenger.of(context).hideCurrentSnackBar();
  }

  /// A poll brought the conversation: if the turn that failed on the phone's side is there after all, the backend got
  /// it, so take back the "Try again".
  void _onAppChanged() {
    final t = _retry;
    if (t == null || !_app.hasTurn(t.id)) return;
    _dropRetry();
    if (!t.isVoice && _text.text.trim() == t.text) _setText('');
  }

  void _setText(String v) {
    if (!mounted) return;
    setState(() => _text.text = v);
  }

  Future<void> _send() async {
    final s = _app;
    final text = _text.text.trim();
    if (text.isEmpty || s.thinking) return;
    // the same words again after a failure are the same turn (same id): the backend never acts on them twice
    final again = _retry;
    final turn = again != null && !again.isVoice && again.text == text ? again : _Turn.text(text);
    setState(_text.clear);
    await _deliver(turn);
  }

  void _useExample(String e) {
    setState(() {
      _text.text = e;
      final at = e.indexOf(_name);
      _text.selection = at >= 0
          ? TextSelection(baseOffset: at, extentOffset: at + _name.length)
          : TextSelection.collapsed(offset: e.length);
    });
    _focus.requestFocus();
  }

  /// Text another screen put in for us ("Try it", "Ask about this chat"): into the box, once.
  void _takeDraft(AppState s) {
    final d = s.draft;
    if (d == null || _recording) return;
    s.draft = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _useExample(d);
    });
  }

  Widget _chips(AppState s) {
    final items = s.chatContext != null ? _aboutChat : _quick;
    return SizedBox(
      height: 36,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 6),
        itemBuilder: (_, i) => ActionChip(
          avatar: Icon(Icons.bolt, size: 15, color: AppColors.accent),
          label: Text(items[i].$1),
          visualDensity: VisualDensity.compact,
          onPressed: s.thinking ? null : () => _useExample(items[i].$2),
        ),
      ),
    );
  }

  Widget _contextChip(AppState s) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(children: [
          Flexible(
            child: Container(
              padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
              decoration: BoxDecoration(
                color: AppColors.srcSurgeonB.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: AppColors.srcSurgeonB.withValues(alpha: 0.45)),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.forum_outlined, size: 15, color: AppColors.srcSurgeonB),
                const SizedBox(width: 6),
                Flexible(
                  child: Text('About: ${s.chatContext!.name}',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppColors.text)),
                ),
                InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => s.setChatContext(null),
                  child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.close, size: 15, color: AppColors.muted)),
                ),
              ]),
            ),
          ),
        ]),
      );

  Widget _recordingBar() {
    final live = _take == _Take.live;
    final shown = _clock.elapsed > _maxRecording ? _maxRecording : _clock.elapsed;
    return Container(
      height: 44,
      padding: EdgeInsets.only(left: 14, right: _take == _Take.paused ? 2 : 14),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: (live ? AppColors.alarm : AppColors.warn).withValues(alpha: 0.5)),
      ),
      child: Row(children: [
        FadeTransition(
          opacity: Tween(begin: 1.0, end: 0.25).animate(_pulse),
          child: StatusDot(live ? AppColors.alarm : AppColors.muted, size: 10),
        ),
        const SizedBox(width: 10),
        Text(mss(shown.inSeconds), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, fontFeatures: [FontFeature.tabularFigures()])),
        const SizedBox(width: 10),
        Expanded(
          child: live
              ? Text('Recording… Arabic, English or French', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: AppColors.muted))
              : Text(_takeNote ?? 'Recording paused',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, height: 1.2, color: AppColors.warn)),
        ),
        if (live) Text('max ${mss(_maxRecording.inSeconds)}', style: TextStyle(fontSize: 11, color: AppColors.muted)),
        if (_take == _Take.paused)
          IconButton(
            tooltip: 'Resume recording',
            visualDensity: VisualDensity.compact,
            onPressed: _sending ? null : _resumeRecording,
            icon: Icon(Icons.play_arrow, color: AppColors.accent),
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    _takeDraft(s);
    return Container(
      decoration: BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.border))),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (s.chatContext != null && !_recording) _contextChip(s),
          if (!_recording) Padding(padding: const EdgeInsets.only(bottom: 8), child: _chips(s)),
          Row(
            children: _recording
                ? [
                    IconButton.filledTonal(
                      tooltip: 'Discard the recording',
                      onPressed: _sending ? null : _cancelRecording,
                      icon: Icon(Icons.delete_outline, color: AppColors.alarm),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: _recordingBar()),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Send the voice message',
                      onPressed: _sending ? null : _sendRecording,
                      icon: const Icon(Icons.arrow_upward),
                    ),
                  ]
                : [
                    IconButton.filledTonal(
                      tooltip: 'Record a voice message (Arabic, English or French)',
                      onPressed: s.thinking || _starting ? null : _startRecording,
                      icon: const Icon(Icons.mic),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _text,
                        focusNode: _focus,
                        minLines: 1,
                        maxLines: 5,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _send(),
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(isDense: true, hintText: 'Ask anything, or tap the mic and speak'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: 'Send to the assistant',
                      onPressed: s.thinking || _text.text.trim().isEmpty ? null : _send,
                      icon: s.thinking
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.arrow_upward),
                    ),
                  ],
          ),
        ]),
      ),
    );
  }
}
