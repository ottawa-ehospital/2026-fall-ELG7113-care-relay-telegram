import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/models.dart';
import '../services/app_state.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Opens the saved notes as a page (from Settings or the Assistant's menu).
Future<void> openNotes(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const Scaffold(body: SafeArea(child: NotesTab()))));

/// What the assistant saved for you (decisions, numbers, what people answered...): search, read, ask about, delete.
/// New notes are added by asking the assistant ("remember that ...").
class NotesTab extends StatefulWidget {
  const NotesTab({super.key});
  @override
  State<NotesTab> createState() => _NotesTabState();
}

class _NotesTabState extends State<NotesTab> {
  List<Memory>? _items;
  String? _error;
  final _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  /// To the Assistant tab with [text] in its box (leaving this page).
  void _toAssistant(String text) {
    final s = context.read<AppState>();
    if (Navigator.of(context).canPop()) Navigator.of(context).pop();
    s.prefill(text);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final api = context.read<AppState>().api;
    if (api == null) return;
    try {
      final items = await api.memories();
      if (mounted) {
        setState(() {
          _items = items;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _delete(Memory m) async {
    if (!await confirm(context, 'Delete this note?', m.text, yes: 'Delete')) return;
    if (!mounted) return;
    await runAction(context, () async {
      await context.read<AppState>().api!.deleteMemory(m.id);
      await _load();
    }, done: 'Note deleted');
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final q = _search.text.trim().toLowerCase();
    final items = (_items ?? const <Memory>[])
        .where((m) => q.isEmpty || m.text.toLowerCase().contains(q) || m.about.toLowerCase().contains(q))
        .toList();
    final topics = <String, List<Memory>>{};
    for (final m in items) {
      topics.putIfAbsent(m.about.trim().isEmpty ? 'Other' : m.about.trim(), () => []).add(m);
    }
    return Column(children: [
      Row(children: [
        if (Navigator.of(context).canPop()) BackButton(color: AppColors.text),
        Expanded(
          child: TabHeader(
            title: 'Notes',
            subtitle: _items == null ? 'What the assistant saved for you' : '${_items!.length} saved',
            trailing: IconButton(
              tooltip: 'Add a note',
              onPressed: () => _toAssistant('Remember that '),
              icon: Icon(Icons.add_circle_outline, color: AppColors.accent),
            ),
          ),
        ),
      ]),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search, size: 20), hintText: 'Search notes'),
        ),
      ),
      Expanded(
        child: _items == null
            ? (_error != null
                ? Center(child: Text(_error!, style: TextStyle(color: AppColors.muted)))
                : const Center(child: CircularProgressIndicator()))
            : RefreshIndicator(
                onRefresh: _load,
                child: items.isEmpty
                    ? ListView(children: [_emptyState(s, q.isNotEmpty)])
                    : ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 24), children: [
                        for (final entry in topics.entries) ...[
                          SectionLabel(entry.key),
                          for (final m in entry.value) _NoteCard(m: m, onDelete: () => _delete(m), onAsk: () => _toAssistant('About my note “${m.text}”: ')),
                        ],
                      ]),
              ),
      ),
    ]);
  }

  Widget _emptyState(AppState s, bool searching) => Padding(
        padding: const EdgeInsets.all(36),
        child: Column(children: [
          Icon(Icons.bookmark_border, size: 44, color: AppColors.muted),
          const SizedBox(height: 12),
          Text(searching ? 'No note matches your search' : 'No notes yet',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: AppColors.text)),
          const SizedBox(height: 6),
          Text('The assistant keeps what matters: dates, numbers, decisions, answers. Or ask it: “remember that …”.',
              textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted, height: 1.4)),
          if (!searching) ...[
            const SizedBox(height: 14),
            FilledButton.icon(onPressed: () => _toAssistant('Remember that '), icon: const Icon(Icons.add), label: const Text('Add a note')),
          ],
        ]),
      );
}

class _NoteCard extends StatelessWidget {
  const _NoteCard({required this.m, required this.onDelete, required this.onAsk});
  final Memory m;
  final VoidCallback onDelete, onAsk;
  @override
  Widget build(BuildContext context) {
    final color = Avatar.colorFor(m.about);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border),
      ),
      child: IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(width: 4, color: color), // the topic's colour
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
              child: _body(),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _body() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SelectableText(m.text, style: TextStyle(fontSize: 14.5, height: 1.4, color: AppColors.text)),
        Row(children: [
          Text('${shortWhen(m.createdAt)} · ${hm(m.createdAt)}', style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
          const Spacer(),
          IconButton(tooltip: 'Ask the assistant about it', visualDensity: VisualDensity.compact, iconSize: 18,
              onPressed: onAsk, icon: Icon(Icons.auto_awesome, color: AppColors.srcAi)),
          IconButton(tooltip: 'Delete', visualDensity: VisualDensity.compact, iconSize: 18,
              onPressed: onDelete, icon: Icon(Icons.delete_outline, color: AppColors.muted)),
        ]),
      ]);
}
