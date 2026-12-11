// Shows what the AI chat remembers about the user (see memory.dart): every
// note can be changed, pinned or deleted, and all of them forgotten.

import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart';
import '../core/look.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'memory.dart';
import 'memory_help.dart';

Future<void> showMemoryDialog(BuildContext context) => showDialog<void>(context: context, builder: (_) => const _MemoryDialog());

class _MemoryDialog extends StatefulWidget {
  const _MemoryDialog();

  @override
  State<_MemoryDialog> createState() => _MemoryDialogState();
}

class _MemoryDialogState extends State<_MemoryDialog> {
  final memory = MemoryStore.instance;

  @override
  void initState() {
    super.initState();
    memory.addListener(_changed);
  }

  @override
  void dispose() {
    memory.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    final text = await askText(context, t('Add a note'));
    if (text == null || text.trim().isEmpty || !mounted) return;
    if (!memory.add(text)) {
      await showError(context, t('The note was not added'), t('It is already there, or there are already {n} notes.', {'n': maxMemoryNotes}));
    }
  }

  Future<void> _edit(MemoryNote note) async {
    final text = await askText(context, t('Change the note'), initial: note.text);
    if (text != null) memory.edit(note.id, text);
  }

  Future<void> _forgetAll() async {
    final sure = await showChoice<bool>(
      context,
      title: t('Forget everything?'),
      message: t('All notes and suggestions will be deleted. Your chats are kept.'),
      choices: [DialogChoice(t('Cancel'), false, primary: true), DialogChoice(t('Forget everything'), true, destructive: true)],
    );
    if (sure == true) memory.clear();
  }

  Future<void> _learnEarlier() async {
    final sure = await confirmLearnEarlier(context, files: AssistSettings.instance.aiMemoryFiles);
    if (sure) await memory.learnEarlier();
  }

  /// What the last update did, or null.
  String? _result() {
    final r = memory.lastResult;
    if (r == null) return null;
    if (r.messages == 0 && r.files == 0) {
      return memory.hasEarlier
          ? t('Nothing new to read. Chats from before the memory was turned on are read only if you choose Learn from earlier chats.')
          : t('Nothing new to read since the last update.');
    }
    return r.files == 0
        ? t('Last update: messages read: {messages}, notes changed: {notes}.', {'messages': r.messages, 'notes': r.changed})
        : t('Last update: messages read: {messages}, files read: {files}, notes changed: {notes}.', {'messages': r.messages, 'files': r.files, 'notes': r.changed});
  }

  /// What accepting [x] would do, in words.
  String _describe(MemorySuggestion x, List<MemoryNote> notes) {
    final old = notes.where((n) => n.id == x.noteId).map((n) => n.text).firstOrNull ?? '';
    return switch (x.op) {
      'forget' => t('Forget: {note}', {'note': old}),
      'update' => t('{new} (instead of: {old})', {'new': x.text, 'old': old}),
      _ => x.text,
    };
  }

  List<Widget> _suggestions(ThemeData theme, List<MemoryNote> notes) {
    final list = memory.suggestions;
    if (list.isEmpty) return const [];
    return [
      Row(
        children: [
          Expanded(child: Text(t('Suggestions from files'), style: theme.textTheme.titleSmall)),
          TextButton(onPressed: memory.rejectAll, child: Text(t('Reject all'))),
          TextButton(onPressed: memory.acceptAll, child: Text(t('Accept all'))),
        ],
      ),
      for (final x in list)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lightbulb_outline),
          title: Text(_describe(x, notes)),
          subtitle: Text(t('From {file}', {'file': x.file})),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(tooltip: t('Reject'), icon: const Icon(Icons.close), onPressed: () => memory.reject(x.id)),
              IconButton(tooltip: t('Accept'), icon: const Icon(Icons.check), onPressed: () => memory.accept(x.id)),
            ],
          ),
        ),
      const Divider(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notes = memory.notes;
    final status = memory.running
        ? t('Learning from your recent messages…')
        : memory.error != null
            ? t('The last update failed: {error}', {'error': memory.error!})
            : _result();
    return AlertDialog(
      title: Row(
        children: [
          Expanded(child: Text(t('What the AI remembers'))),
          IconButton(tooltip: 'About the AI memory' /* English, like the explanation (memory_help.dart) */, icon: const Icon(Icons.info_outline), onPressed: () => showMemoryHelp(context)),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              AssistSettings.instance.aiMemoryFiles
                  ? t('Learned from what you write in the chats and the files you attach, a few minutes after you stop. Answers are not used. What comes from files is only suggested. Pinned notes are only changed by you.')
                  : t('Learned from what you write in the chats, a few minutes after you stop. Answers and attached files are not used. Pinned notes are only changed by you.'),
              style: theme.textTheme.bodySmall,
            ),
            if (status != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(status, style: theme.textTheme.bodySmall)),
            if (memory.saveError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(t('The notes could not be saved: {error}', {'error': memory.saveError!}), style: TextStyle(color: theme.colorScheme.error)),
              ),
            const SizedBox(height: 8),
            Flexible(
              child: notes.isEmpty && memory.suggestions.isEmpty
                  ? Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Text(t('Nothing yet.'), textAlign: TextAlign.center))
                  : ListView(
                      shrinkWrap: true,
                      children: [
                        ..._suggestions(theme, notes),
                        for (final n in notes)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(n.text),
                            subtitle: n.sources.isEmpty ? Text(t('Written by you')) : null,
                            leading: IconButton(
                              tooltip: n.pinned ? t('Unpin') : t('Pin'),
                              icon: Icon(n.pinned ? Icons.push_pin : Icons.push_pin_outlined),
                              onPressed: () => memory.setPinned(n.id, !n.pinned),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(tooltip: t('Change'), icon: const Icon(Icons.edit_outlined), onPressed: () => _edit(n)),
                                IconButton(tooltip: t('Delete'), icon: const Icon(Icons.delete_outline), onPressed: () => memory.delete(n.id)),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: notes.isEmpty && memory.suggestions.isEmpty ? null : _forgetAll, child: Text(t('Forget everything'))),
        TextButton(onPressed: notes.length >= maxMemoryNotes ? null : _add, child: Text(t('Add a note'))),
        if (memory.hasEarlier)
          TextButton(
            onPressed: memory.running || !memory.active ? null : _learnEarlier,
            child: Text(t('Learn from earlier chats')),
          ),
        TextButton(
          onPressed: memory.running || !memory.active ? null : () => memory.update(),
          child: Text(t('Learn now')),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: Text(t('Close'))),
      ],
    );
  }
}
