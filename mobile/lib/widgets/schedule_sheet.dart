import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../services/calendar_logic.dart';
import '../theme.dart';
import 'common.dart';

/// The "New" sheet of the Calendar: a message to someone, a reminder, or a request to the assistant, at a date and
/// time (from the slot that was tapped), optionally repeating. Returns the scheduled item, or null if cancelled.
Future<ScheduledItem?> showScheduleSheet(BuildContext context, {DateTime? at, TgChat? chat, String kind = 'message'}) =>
    showModalBottomSheet<ScheduledItem>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      builder: (_) => ScheduleSheet(at: at, chat: chat, kind: kind),
    );

class ScheduleSheet extends StatefulWidget {
  const ScheduleSheet({super.key, this.at, this.chat, this.kind = 'message'});
  final DateTime? at;
  final TgChat? chat;
  final String kind;
  @override
  State<ScheduleSheet> createState() => _ScheduleSheetState();
}

/// Someone a message can go to: a chat (has an id) or a contact (a name the backend resolves).
class _Recipient {
  const _Recipient(this.name, {this.chatId, this.kind = 'person'});
  final String name;
  final String? chatId;
  final String kind;
}

class _ScheduleSheetState extends State<ScheduleSheet> {
  late String _kind = widget.kind;
  late DateTime _at;
  String _repeat = 'none';
  bool _voice = false, _saving = false;
  String? _error;
  _Recipient? _to;
  final _recipientText = TextEditingController();
  final _text = TextEditingController();

  static const _kinds = [
    ('message', Icons.send_outlined, 'Message'),
    ('reminder', Icons.alarm, 'Reminder'),
    ('agent', Icons.auto_awesome_outlined, 'Ask assistant'),
  ];

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    var at = widget.at ?? DateTime(now.year, now.month, now.day, now.hour + 1);
    if (!at.isAfter(now)) at = DateTime(now.year, now.month, now.day, now.hour + 1); // a slot in the past: the next hour
    _at = at;
    final c = widget.chat;
    if (c != null) {
      _to = _Recipient(c.name, chatId: c.chatId, kind: c.kind);
      _recipientText.text = c.name;
    }
  }

  @override
  void dispose() {
    _recipientText.dispose();
    _text.dispose();
    super.dispose();
  }

  List<_Recipient> _options(AppState s) {
    final seen = <String>{};
    final out = <_Recipient>[];
    for (final c in s.chats ?? const <TgChat>[]) {
      if (c.kind == 'channel' || c.kind == 'bot') continue;
      if (seen.add(c.name.toLowerCase())) out.add(_Recipient(c.name, chatId: c.chatId, kind: c.kind));
    }
    for (final c in s.contacts) {
      if (c.linked && seen.add(c.name.toLowerCase())) out.add(_Recipient(c.name));
    }
    return out;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _at,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (d != null) setState(() => _at = DateTime(d.year, d.month, d.day, _at.hour, _at.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at));
    if (t != null) setState(() => _at = DateTime(_at.year, _at.month, _at.day, t.hour, t.minute));
  }

  Future<void> _save() async {
    final s = context.read<AppState>();
    final text = _text.text.trim();
    final typed = _recipientText.text.trim();
    setState(() => _error = null);
    if (_kind == 'message' && _to == null && typed.isEmpty) return setState(() => _error = 'Who should the message go to?');
    if (text.isEmpty) return setState(() => _error = _kind == 'agent' ? 'What should the assistant do?' : 'Write the message first.');
    if (!_at.isAfter(DateTime.now())) return setState(() => _error = 'Pick a time in the future.');
    setState(() => _saving = true);
    try {
      final to = _to != null && _to!.name == typed ? _to : null; // typed something else after picking: use the text
      final item = await s.api!.addSchedule(
        kind: _kind,
        text: text,
        runAt: _at,
        repeat: _repeat,
        chatId: _kind == 'message' ? to?.chatId : null,
        recipient: _kind == 'message' && to?.chatId == null ? (to?.name ?? typed) : null,
        format: _kind == 'message' && _voice ? 'voice' : 'text',
      );
      if (mounted) Navigator.of(context).pop(item);
    } catch (e) {
      if (mounted) setState(() => _error = '$e'); // e.g. several people called Hesam: the list, to pick from
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final voice = s.status?.voice == true;
    final color = switch (_kind) { 'reminder' => AppColors.warn, 'agent' => AppColors.srcAi, _ => AppColors.accent };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('New', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: AppColors.text)),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [for (final (k, icon, label) in _kinds) ButtonSegment(value: k, icon: Icon(icon, size: 18), label: Text(label))],
              selected: {_kind},
              onSelectionChanged: (v) => setState(() => _kind = v.first),
            ),
          ),
          const SizedBox(height: 16),
          if (_kind == 'message') ...[
            _label('To'),
            Autocomplete<_Recipient>(
              initialValue: TextEditingValue(text: _recipientText.text),
              displayStringForOption: (r) => r.name,
              optionsBuilder: (v) {
                final q = v.text.trim().toLowerCase();
                final all = _options(s);
                return q.isEmpty ? all.take(8) : all.where((r) => r.name.toLowerCase().contains(q)).take(8);
              },
              onSelected: (r) => setState(() {
                _to = r;
                _recipientText.text = r.name;
              }),
              fieldViewBuilder: (context, controller, focus, onSubmit) => TextField(
                controller: controller,
                focusNode: focus,
                onChanged: (v) => _recipientText.text = v,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'A name, e.g. Hesam',
                  prefixIcon: Padding(
                    padding: const EdgeInsets.all(8),
                    child: _to != null && controller.text == _to!.name ? Avatar(_to!.name, size: 24) : const Icon(Icons.person_search_outlined, size: 20),
                  ),
                ),
              ),
              optionsViewBuilder: (context, onSelected, options) => Align(
                alignment: Alignment.topLeft,
                child: Material(
                  color: AppColors.surface2,
                  elevation: 6,
                  borderRadius: BorderRadius.circular(12),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260, maxWidth: 420),
                    child: ListView(padding: EdgeInsets.zero, shrinkWrap: true, children: [
                      for (final r in options)
                        ListTile(
                          dense: true,
                          leading: Avatar(r.name, size: 30, icon: r.kind == 'group' ? Icons.groups_2_outlined : null),
                          title: Text(r.name, style: TextStyle(color: AppColors.text)),
                          subtitle: Text(r.chatId != null ? (r.kind == 'group' ? 'Group' : 'Chat') : 'Contact',
                              style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
                          onTap: () => onSelected(r),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],
          _label(switch (_kind) { 'reminder' => 'Remind me to', 'agent' => 'What should the assistant do?', _ => 'Message' }),
          TextField(
            controller: _text,
            minLines: 2,
            maxLines: 6,
            decoration: InputDecoration(
              hintText: switch (_kind) {
                'reminder' => 'Call the lab about the results',
                'agent' => 'Tell me what is new, and read Hesam\'s messages',
                _ => 'Happy birthday! 🎉',
              },
            ),
          ),
          if (_kind == 'message' && voice)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _voice,
              onChanged: (v) => setState(() => _voice = v),
              secondary: Icon(Icons.graphic_eq, color: _voice ? AppColors.accent : AppColors.muted),
              title: const Text('Send as a voice note'),
              subtitle: Text('Read by the assistant\'s voice', style: TextStyle(fontSize: 12, color: AppColors.muted)),
            ),
          const SizedBox(height: 12),
          _label('When'),
          Row(children: [
            Expanded(child: _pill(Icons.event, longDay(_at), _pickDate)),
            const SizedBox(width: 8),
            _pill(Icons.schedule, hhmm(_at), _pickTime),
          ]),
          const SizedBox(height: 14),
          _label('Repeat'),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final r in ScheduledItem.repeatNames.entries)
              ChoiceChip(
                label: Text(r.key == 'none' ? 'Once' : r.value),
                selected: _repeat == r.key,
                selectedColor: color.withValues(alpha: 0.2),
                onSelected: (_) => setState(() => _repeat = r.key),
              ),
          ]),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: AppColors.alarm.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(12)),
              child: Text(_error!, style: TextStyle(color: AppColors.text, fontSize: 13)),
            ),
          ],
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: color, padding: const EdgeInsets.symmetric(vertical: 14)),
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.onAccent))
                  : Icon(Icons.check, color: AppColors.onAccent),
              label: Text('Schedule', style: TextStyle(color: AppColors.onAccent, fontWeight: FontWeight.w700)),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _label(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.muted, letterSpacing: 0.3)),
      );

  Widget _pill(IconData icon, String text, VoidCallback onTap) => InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(12), border: Border.all(color: AppColors.border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 18, color: AppColors.accent),
            const SizedBox(width: 8),
            Flexible(child: Text(text, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text))),
          ]),
        ),
      );
}
