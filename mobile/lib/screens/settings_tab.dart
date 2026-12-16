import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../config.dart';
import '../models/models.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/telegram_dialog.dart';
import 'notes_tab.dart';

/// Telegram account, voice, incoming messages, appearance, the conversation, help and about.
class SettingsTab extends StatelessWidget {
  const SettingsTab({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final st = s.status;
    final connected = st?.telegramConnected == true;
    return Column(children: [
      const TabHeader(title: 'Settings'),
      Expanded(
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 32), children: [
          // ---- account
          _AccountCard(connected: connected, account: st?.telegramAccount, error: st?.telegramError),

          // ---- voice
          const SectionLabel('Voice'),
          _Group(children: [
            SwitchListTile(
              value: s.speakReplies && st?.voice == true,
              onChanged: st?.voice == true ? s.setSpeakReplies : null,
              secondary: const Icon(Icons.record_voice_over_outlined),
              title: const Text('Speak replies'),
              subtitle: Text(st?.voice == true ? 'Read answers and new messages aloud while the app is open' : 'Needs voice on the backend (OpenAI key)',
                  style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
            ),
            _divider(),
            ListTile(
              leading: const Icon(Icons.translate),
              title: const Text('Languages I understand'),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: (st?.voiceLanguages ?? const []).isEmpty
                    ? Text('Any language', style: TextStyle(color: AppColors.muted))
                    : Wrap(spacing: 6, runSpacing: 6, children: [
                        for (final c in st!.voiceLanguages)
                          Chip(
                            label: Text(languageNames[c] ?? c.toUpperCase()),
                            visualDensity: VisualDensity.compact,
                            backgroundColor: AppColors.accent.withValues(alpha: 0.12),
                            side: BorderSide(color: AppColors.accent.withValues(alpha: 0.4)),
                          ),
                      ]),
              ),
            ),
          ]),

          // ---- incoming
          const SectionLabel('Incoming messages'),
          _Group(children: [
            ListTile(
              leading: const Icon(Icons.move_to_inbox_outlined),
              title: Text(st?.relayIncoming == 'messaged' ? 'Only people you messaged' : 'Everyone who writes to you privately'),
              subtitle: Text(
                st?.relayIncoming == 'messaged'
                    ? 'Replies from people you contacted through the assistant come in and are reported.'
                    : 'Private messages come in and the assistant tells you what was said. Groups only after you wrote there; never channels or bots.',
                style: TextStyle(fontSize: 12.5, color: AppColors.muted),
              ),
            ),
          ]),

          // ---- appearance
          const SectionLabel('Appearance'),
          _PalettePicker(selected: s.palette, onPick: s.setPalette),

          // ---- conversation
          const SectionLabel('Conversation'),
          _Group(children: [
            ListTile(
              leading: const Icon(Icons.bookmark_outline),
              title: const Text('Saved notes'),
              subtitle: Text('What the assistant kept for you', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => openNotes(context),
            ),
            _divider(),
            ListTile(
              leading: const Icon(Icons.calendar_month_outlined),
              title: const Text('Calendar'),
              subtitle: Text('Scheduled messages, reminders and requests', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => s.goTo(2),
            ),
            _divider(),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Refresh Telegram contacts'),
              subtitle: Text('${s.contacts.length} contacts', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              onTap: connected
                  ? () => runAction(context, () async {
                        final n = await s.syncContacts();
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$n Telegram contacts')));
                      })
                  : null,
            ),
            _divider(),
            ListTile(
              leading: Icon(Icons.restart_alt, color: AppColors.alarm),
              title: Text('New conversation', style: TextStyle(color: AppColors.alarm)),
              subtitle: Text('Clears the conversation with the assistant. Chats and notes stay.', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              onTap: () async {
                if (await confirm(context, 'Start a new conversation?', 'This clears the conversation here. Your Telegram chats and saved notes stay.') &&
                    context.mounted) {
                  await runAction(context, s.newConversation, done: 'New conversation started');
                }
              },
            ),
          ]),

          // ---- help
          const SectionLabel('Help'),
          _Group(children: [
            ListTile(
              leading: const Icon(Icons.menu_book_outlined),
              title: const Text('What can the assistant do?'),
              subtitle: Text('Every feature, with examples to try', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const GuideScreen())),
            ),
            _divider(),
            ListTile(
              leading: const Icon(Icons.flag_outlined),
              title: const Text('Show “Get started” again'),
              onTap: () {
                s.restoreGuide();
                s.goTo(0);
              },
            ),
          ]),

          // ---- about
          const SectionLabel('About'),
          _Group(children: [
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Surgical AI Assistant'),
              subtitle: Text('Version 3.3 · ${Uri.tryParse(kBackendUrl)?.host ?? kBackendUrl}', style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
            ),
            _divider(),
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: const Text('Change backend'),
              onTap: () async {
                if (await confirm(context, 'Disconnect from this backend?', 'You can connect again from the next screen.', yes: 'Disconnect') && context.mounted) {
                  s.disconnect();
                }
              },
            ),
          ]),
        ]),
      ),
    ]);
  }

  static Widget _divider() => Divider(height: 1, indent: 56, color: AppColors.border);
}

class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
        child: Material(color: Colors.transparent, child: Column(children: children)),
      );
}

class _AccountCard extends StatelessWidget {
  const _AccountCard({required this.connected, this.account, this.error});
  final bool connected;
  final String? account, error;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          gradient: LinearGradient(
            colors: connected
                ? [AppColors.accent.withValues(alpha: 0.22), AppColors.accent2.withValues(alpha: 0.12)]
                : [AppColors.warn.withValues(alpha: 0.18), AppColors.surface],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          border: Border.all(color: (connected ? AppColors.accent : AppColors.warn).withValues(alpha: 0.4)),
        ),
        child: Row(children: [
          connected ? Avatar(account ?? 'Me', size: 52) : Avatar('?', size: 52, icon: Icons.link_off),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(connected ? (account ?? 'Telegram') : 'Telegram not connected',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.text)),
              const SizedBox(height: 2),
              Row(children: [
                StatusDot(connected ? AppColors.ok : AppColors.warn, size: 7),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(connected ? 'Connected · the assistant uses this account' : (error ?? 'Connect to read and send messages'),
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
                ),
              ]),
            ]),
          ),
          FilledButton.tonal(onPressed: () => showTelegramDialog(context), child: Text(connected ? 'Manage' : 'Connect')),
        ]),
      );
}

/// The colour palettes, each shown as a small preview of the app in it.
class _PalettePicker extends StatelessWidget {
  const _PalettePicker({required this.selected, required this.onPick});
  final Palette selected;
  final ValueChanged<Palette> onPick;
  @override
  Widget build(BuildContext context) => TwoColumns(
        children: [
          for (final p in Palette.all)
            InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => onPick(p),
              child: Container(
                height: 112,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: p.bg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: p.id == selected.id ? p.accent : p.border, width: p.id == selected.id ? 2.2 : 1),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Text(p.name, style: TextStyle(color: p.text, fontWeight: FontWeight.w700)),
                    const Spacer(),
                    if (p.id == selected.id) Icon(Icons.check_circle, size: 18, color: p.accent),
                  ]),
                  const Spacer(),
                  // a tiny conversation in this palette
                  Align(
                    alignment: Alignment.centerRight,
                    child: Container(width: 54, height: 12, decoration: BoxDecoration(color: p.me.withValues(alpha: 0.5), borderRadius: BorderRadius.circular(6))),
                  ),
                  const SizedBox(height: 5),
                  Container(width: 72, height: 12, decoration: BoxDecoration(color: p.ai.withValues(alpha: 0.4), borderRadius: BorderRadius.circular(6))),
                  const SizedBox(height: 8),
                  Row(children: [for (final c in p.chart.take(5)) Expanded(child: Container(height: 6, margin: const EdgeInsets.only(right: 3), decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))))]),
                ]),
              ),
            ),
        ],
      );
}

// ------------------------------------------------------------------ the feature guide

/// Every feature, with examples. "Try" puts the example in the assistant's box.
class GuideScreen extends StatelessWidget {
  const GuideScreen({super.key});

  static const sections = [
    (Icons.mic_none, 'Talk to it', 'Tap the mic and speak Arabic, English or French, or type. It answers in your language.', [
      'What is new on my Telegram?',
      'Who are the last 10 people I talked to?',
    ]),
    (Icons.hearing_outlined, 'Hear what people said', 'New messages come in by themselves and are read aloud. Ask about anyone.', [
      'NAME just wrote to me, what did they say?',
      'Any unread messages?',
    ]),
    (Icons.send_outlined, 'Send for you', 'It sends right away from your account: text, a voice note, or both.', [
      'Tell NAME I am running late',
      'Send NAME a voice message: I will call you after the surgery',
    ]),
    (Icons.translate, 'Translate', 'Speak in one language, send in another. Or translate what you received.', [
      'Tell NAME in French that the meeting moved to 3 pm, as a voice message',
      'Translate the last message I received into English',
    ]),
    (Icons.groups_outlined, 'Several people at once', 'Message a few people, and their replies come back here as they arrive.', [
      'Ask NAME, NAME and NAME whether the meeting at 5 works',
    ]),
    (Icons.reply, 'Reply', '“Answer him” goes to whoever wrote last. From a chat, “reply” means that chat.', [
      'Answer him: yes, see you at 8',
    ]),
    (Icons.manage_search, 'Search and organise', 'Find messages, forward them, mark chats read, look up profiles.', [
      'Find the message where NAME sent the address',
      'Mark all my chats with unread messages as read',
    ]),
    (Icons.calendar_month_outlined, 'Schedule', 'Messages sent later (even with the app closed), reminders, and requests it does at a time. All in the Calendar tab.', [
      'On 5 December at 9 am send NAME: happy birthday!',
      'Every weekday at 8 ask NAME for the OR list',
      'Every morning at 8 tell me what is new',
    ]),
    (Icons.bookmark_add_outlined, 'Remember', 'It saves what matters, and finds it again later (Settings > Saved notes).', [
      'Remember that the OR meeting moved to Thursday 8 am',
      'What did I save about NAME?',
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    final s = context.read<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('What it can do')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        Text('Ask in your own words: these are only examples. If a name fits several people, it asks which one.',
            style: TextStyle(color: AppColors.muted, height: 1.4)),
        const SizedBox(height: 8),
        for (final (icon, title, text, examples) in sections)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
                  child: Icon(icon, size: 20, color: AppColors.accent),
                ),
                const SizedBox(width: 12),
                Expanded(child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.text))),
              ]),
              const SizedBox(height: 8),
              Text(text, style: TextStyle(color: AppColors.muted, height: 1.35)),
              const SizedBox(height: 6),
              for (final e in examples)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(children: [
                    Expanded(child: Text('“${e.replaceAll('NAME', '…')}”', style: TextStyle(fontStyle: FontStyle.italic, color: AppColors.text))),
                    TextButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        s.prefill(e);
                      },
                      child: const Text('Try'),
                    ),
                  ]),
                ),
            ]),
          ),
      ]),
    );
  }
}
