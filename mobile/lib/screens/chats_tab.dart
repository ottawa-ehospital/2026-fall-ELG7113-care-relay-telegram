import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/api_client.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/schedule_sheet.dart';
import '../widgets/telegram_dialog.dart';

/// Your Telegram, browsable: chats (newest first, unread marked) and contacts. Open a chat to read it and reply
/// yourself, or hand it to the assistant ("summarize this", "reply by voice in French").
class ChatsTab extends StatefulWidget {
  const ChatsTab({super.key});
  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

enum _Filter { all, unread, people, groups }

class _ChatsTabState extends State<ChatsTab> {
  final _search = TextEditingController();
  int _segment = 0; // 0 chats, 1 contacts
  _Filter _filter = _Filter.all;
  bool _asked = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(String name) {
    final q = _search.text.trim().toLowerCase();
    return q.isEmpty || name.toLowerCase().contains(q);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final connected = s.status?.telegramConnected == true;
    if (connected && s.chats == null && !s.loadingChats && !_asked) {
      _asked = true; // first time the tab is shown
      WidgetsBinding.instance.addPostFrameCallback((_) => s.loadChats());
    }
    return Column(children: [
      TabHeader(
        title: 'Chats',
        subtitle: connected ? (s.unreadChats > 0 ? '${s.unreadChats} with unread messages' : 'All caught up') : 'Telegram not connected',
        trailing: IconButton(
          tooltip: 'Refresh',
          onPressed: connected ? () => _segment == 0 ? s.loadChats() : runAction(context, () => s.syncContacts().then((_) {})) : null,
          icon: s.loadingChats ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            prefixIcon: const Icon(Icons.search, size: 20),
            hintText: _segment == 0 ? 'Search chats' : 'Search contacts',
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(_search.clear)),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: SizedBox(
          width: double.infinity,
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, icon: Icon(Icons.chat_bubble_outline, size: 18), label: Text('Chats')),
              ButtonSegment(value: 1, icon: Icon(Icons.people_outline, size: 18), label: Text('Contacts')),
            ],
            selected: {_segment},
            onSelectionChanged: (v) => setState(() => _segment = v.first),
          ),
        ),
      ),
      const SizedBox(height: 8),
      Expanded(child: !connected ? const _NotConnected() : (_segment == 0 ? _chatList(s) : _contactList(s))),
    ]);
  }

  Widget _chatList(AppState s) {
    if (s.chats == null) {
      return s.chatsError != null
          ? _ErrorState(message: s.chatsError!, onRetry: s.loadChats)
          : const Center(child: CircularProgressIndicator());
    }
    final keep = switch (_filter) {
      _Filter.all => (TgChat c) => true,
      _Filter.unread => (TgChat c) => c.unread > 0,
      _Filter.people => (TgChat c) => c.isPerson,
      _Filter.groups => (TgChat c) => c.isGroup,
    };
    final list = s.chats!.where((c) => keep(c) && _matches(c.name)).toList();
    return Column(children: [
      SizedBox(
        height: 38,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 16), children: [
          for (final (f, label) in [(_Filter.all, 'All'), (_Filter.unread, 'Unread'), (_Filter.people, 'People'), (_Filter.groups, 'Groups')])
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(label),
                selected: _filter == f,
                selectedColor: AppColors.accent.withValues(alpha: 0.2),
                onSelected: (_) => setState(() => _filter = f),
              ),
            ),
        ]),
      ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: s.loadChats,
          child: list.isEmpty
              ? ListView(children: [
                  Padding(
                    padding: const EdgeInsets.all(40),
                    child: Text(_search.text.isEmpty ? 'No chats here' : 'No chat matches “${_search.text}”',
                        textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
                  ),
                ])
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: 16),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => Divider(indent: 76, height: 1, color: AppColors.border.withValues(alpha: 0.6)),
                  itemBuilder: (_, i) => _ChatRow(chat: list[i]),
                ),
        ),
      ),
    ]);
  }

  Widget _contactList(AppState s) {
    final people = s.contacts.where((c) => _matches(c.name)).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    if (people.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.people_outline, size: 40, color: AppColors.muted),
            const SizedBox(height: 10),
            Text(_search.text.isEmpty ? 'No contacts yet' : 'No contact matches “${_search.text}”', style: TextStyle(color: AppColors.muted)),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => runAction(context, () => s.syncContacts().then((_) {})),
              icon: const Icon(Icons.sync, size: 18),
              label: const Text('Load my Telegram contacts'),
            ),
          ]),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: people.length,
      itemBuilder: (_, i) => ListTile(
        leading: Avatar(people[i].name, size: 40),
        title: Text(people[i].name, style: TextStyle(color: AppColors.text, fontWeight: FontWeight.w500)),
        subtitle: Text(people[i].linked ? 'On Telegram' : 'No Telegram account', style: TextStyle(fontSize: 12, color: AppColors.muted)),
        trailing: Icon(Icons.chevron_right, color: AppColors.muted),
        onTap: () => _contactActions(context, s, people[i]),
      ),
    );
  }

  void _contactActions(BuildContext context, AppState s, Contact c) {
    final chat = s.chats?.where((x) => x.name == c.name).firstOrNull;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Avatar(c.name, size: 56),
          const SizedBox(height: 8),
          Text(c.name, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.text)),
          const SizedBox(height: 8),
          _ActionTile(Icons.edit_outlined, 'Write a message', 'The assistant sends it for you', () {
            Navigator.pop(sheet);
            s.prefill('Tell ${c.name}: ');
          }),
          _ActionTile(Icons.record_voice_over_outlined, 'Send a voice message', 'In any of your languages, or translated', () {
            Navigator.pop(sheet);
            s.prefill('Send ${c.name} a voice message: ');
          }),
          _ActionTile(Icons.hearing_outlined, 'What did they say?', 'Read and sum up their latest messages', () {
            Navigator.pop(sheet);
            s.prefill('What did ${c.name} say in their latest messages?');
          }),
          _ActionTile(Icons.schedule_send_outlined, 'Schedule a message', 'Sent at a time you pick, even with the app closed', () {
            Navigator.pop(sheet);
            showScheduleSheet(context, chat: chat);
          }),
          if (chat != null)
            _ActionTile(Icons.forum_outlined, 'Open the chat', 'Read it and reply yourself', () {
              Navigator.pop(sheet);
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(chat: chat)));
            }),
          const SizedBox(height: 8),
        ]),
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile(this.icon, this.title, this.subtitle, this.onTap);
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: AppColors.accent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, size: 20, color: AppColors.accent),
        ),
        title: Text(title, style: TextStyle(color: AppColors.text, fontWeight: FontWeight.w600)),
        subtitle: Text(subtitle, style: TextStyle(fontSize: 12.5, color: AppColors.muted)),
        onTap: onTap,
      );
}

class _ChatRow extends StatelessWidget {
  const _ChatRow({required this.chat});
  final TgChat chat;

  static IconData? iconFor(TgChat c) => switch (c.kind) {
        'group' => Icons.groups_2_outlined,
        'channel' => Icons.campaign_outlined,
        'bot' => Icons.smart_toy_outlined,
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final unread = chat.unread > 0;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
      leading: Avatar(chat.name, size: 48, icon: iconFor(chat)),
      title: Row(children: [
        Expanded(
          child: Text(chat.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: AppColors.text, fontWeight: unread ? FontWeight.w700 : FontWeight.w500)),
        ),
        Text(shortWhen(chat.lastDate), style: TextStyle(fontSize: 12, color: unread ? AppColors.accent : AppColors.muted)),
      ]),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Row(children: [
          if (chat.lastOut) Padding(padding: const EdgeInsets.only(right: 4), child: Icon(Icons.done_all, size: 15, color: AppColors.accent2)),
          Expanded(
            child: Text(chat.lastText.isEmpty ? ' ' : chat.lastText,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: unread ? AppColors.text : AppColors.muted)),
          ),
          if (unread)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(10)),
              child: Text('${chat.unread}', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: AppColors.onAccent)),
            ),
        ]),
      ),
      onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ChatScreen(chat: chat))),
    );
  }
}

class _NotConnected extends StatelessWidget {
  const _NotConnected();
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.link_off, size: 44, color: AppColors.muted),
            const SizedBox(height: 12),
            Text('Connect your Telegram', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: AppColors.text)),
            const SizedBox(height: 6),
            Text('Your chats and contacts show up here once Telegram is connected.',
                textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
            const SizedBox(height: 14),
            FilledButton.icon(onPressed: () => showTelegramDialog(context), icon: const Icon(Icons.send), label: const Text('Connect Telegram')),
          ]),
        ),
      );
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;
  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.cloud_off_outlined, size: 40, color: AppColors.alarm),
            const SizedBox(height: 10),
            Text(message, textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
          ]),
        ),
      );
}

// ------------------------------------------------------------------ one chat

/// One Telegram chat: its latest messages, a reply box (text or voice note), and shortcuts to the assistant.
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key, required this.chat});
  final TgChat chat;
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  List<TgMessage>? _messages;
  String? _error;
  final _reply = TextEditingController();
  bool _sending = false, _asVoice = false;

  TgChat get chat => widget.chat;
  ChatContext get _context => ChatContext(chat.chatId, chat.name);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reply.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final msgs = await context.read<AppState>().api!.chatMessages(chat.chatId);
      if (mounted) {
        setState(() {
          _messages = msgs;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// Back to the Assistant tab, about this chat, with [text] ready in the box.
  void _ask(String text) {
    final s = context.read<AppState>();
    Navigator.of(context).pop();
    s.prefill(text, context: _context);
  }

  Future<void> _send() async {
    final text = _reply.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final detail = await context.read<AppState>().replyInChat(chat, text, format: _asVoice ? 'voice' : 'text');
      _reply.clear();
      messenger.showSnackBar(SnackBar(content: Text(detail)));
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('$e'), backgroundColor: AppColors.alarm));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final voice = context.watch<AppState>().status?.voice == true;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(children: [
          Avatar(chat.name, size: 36, icon: _ChatRow.iconFor(chat)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(chat.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.text)),
              Text(
                [if (chat.username != null) '@${chat.username}', switch (chat.kind) { 'group' => 'Group', 'channel' => 'Channel', 'bot' => 'Bot', _ => 'Person' }].join(' · '),
                style: TextStyle(fontSize: 12, color: AppColors.muted),
              ),
            ]),
          ),
        ]),
        actions: [
          IconButton(tooltip: 'Refresh', onPressed: _load, icon: const Icon(Icons.refresh)),
          IconButton(
            tooltip: 'Schedule a message',
            onPressed: () async {
              final item = await showScheduleSheet(context, chat: chat);
              if (item != null && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Scheduled. It is in your Calendar.')));
              }
            },
            icon: const Icon(Icons.schedule_send_outlined),
          ),
          IconButton(
            tooltip: 'Ask the assistant about this chat',
            onPressed: () => _ask('Summarize this chat'),
            icon: Icon(Icons.auto_awesome, color: AppColors.srcAi),
          ),
        ],
      ),
      body: Column(children: [
        // what the assistant can do with this chat
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(12, 4, 12, 4), children: [
            for (final (icon, label, text) in [
              (Icons.summarize_outlined, 'Summarize', 'Summarize this chat'),
              (Icons.translate, 'Translate', 'Translate their last messages into English'),
              (Icons.record_voice_over_outlined, 'Reply by voice', 'Reply to them by voice: '),
              (Icons.bookmark_add_outlined, 'Save key points', 'Save the important points of this chat to my notes'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ActionChip(
                  avatar: Icon(icon, size: 16, color: AppColors.srcAi),
                  label: Text(label),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _ask(text),
                ),
              ),
          ]),
        ),
        Divider(height: 1, color: AppColors.border),
        Expanded(child: _body()),
        _replyBar(voice),
      ]),
    );
  }

  Widget _body() {
    if (_error != null) return _ErrorState(message: _error!, onRetry: _load);
    final msgs = _messages;
    if (msgs == null) return const Center(child: CircularProgressIndicator());
    if (msgs.isEmpty) return Center(child: Text('No messages yet', style: TextStyle(color: AppColors.muted)));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        reverse: true,
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
        itemCount: msgs.length,
        itemBuilder: (_, i) {
          final m = msgs[msgs.length - 1 - i];
          return _MessageBubble(m: m, group: chat.isGroup, onListen: () => _ask('What did they say in their voice message (sent ${shortWhen(m.date)})?'));
        },
      ),
    );
  }

  Widget _replyBar(bool voice) => Container(
        decoration: BoxDecoration(color: AppColors.surface, border: Border(top: BorderSide(color: AppColors.border))),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
        child: SafeArea(
          top: false,
          child: Row(children: [
            if (voice)
              IconButton(
                tooltip: _asVoice ? 'Sending as a voice note (tap for text)' : 'Sending as text (tap for a voice note)',
                onPressed: () => setState(() => _asVoice = !_asVoice),
                icon: Icon(_asVoice ? Icons.graphic_eq : Icons.notes, color: _asVoice ? AppColors.accent : AppColors.muted),
              ),
            Expanded(
              child: TextField(
                controller: _reply,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(isDense: true, hintText: _asVoice ? 'Type it, it goes as a voice note' : 'Reply to ${chat.name.split(' ').first}'),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(
              tooltip: 'Send',
              onPressed: _sending || _reply.text.trim().isEmpty ? null : _send,
              icon: _sending
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(_asVoice ? Icons.keyboard_voice : Icons.send),
            ),
          ]),
        ),
      );
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.m, required this.group, required this.onListen});
  final TgMessage m;
  final bool group;
  final VoidCallback onListen;

  @override
  Widget build(BuildContext context) {
    final color = m.out ? AppColors.outgoing : AppColors.srcSurgeonB;
    return Align(
      alignment: m.out ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: color.withValues(alpha: m.out ? 0.18 : 0.10),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(m.out ? 16 : 4),
              bottomRight: Radius.circular(m.out ? 4 : 16),
            ),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (group && !m.out) Text(m.sender, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Avatar.colorFor(m.sender))),
            if (m.voice)
              InkWell(
                onTap: onListen,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.graphic_eq, size: 18, color: color),
                  const SizedBox(width: 6),
                  Flexible(child: Text('Voice message · ask what was said', style: TextStyle(fontSize: 14, color: AppColors.text))),
                  const SizedBox(width: 4),
                  Icon(Icons.auto_awesome, size: 14, color: AppColors.srcAi),
                ]),
              )
            else
              SelectableText(m.text, style: TextStyle(fontSize: 14.5, height: 1.35, color: AppColors.text)),
            const SizedBox(height: 2),
            Align(
              alignment: Alignment.bottomRight,
              child: Text(m.date == null ? '' : hm(m.date!), style: TextStyle(fontSize: 10.5, color: AppColors.muted)),
            ),
          ]),
        ),
      ),
    );
  }
}
