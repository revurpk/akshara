// Shows what the AI chat remembers about the user (see memory.dart): every
// note can be changed, pinned or deleted, and all of them forgotten.

import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart';
import '../core/look.dart';
import '../l10n/l10n.dart';
import 'memory.dart';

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
      message: t('All notes will be deleted. Your chats are kept.'),
      choices: [DialogChoice(t('Cancel'), false, primary: true), DialogChoice(t('Forget everything'), true, destructive: true)],
    );
    if (sure == true) memory.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final notes = memory.notes;
    final status = memory.running
        ? t('Learning from your recent messages…')
        : memory.error != null
            ? t('The last update failed: {error}', {'error': memory.error!})
            : null;
    return AlertDialog(
      title: Text(t('What the AI remembers')),
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('Learned from what you write in the chats, a few minutes after you stop. Answers and attached files are not used. Pinned notes are only changed by you.'),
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
              child: notes.isEmpty
                  ? Padding(padding: const EdgeInsets.symmetric(vertical: 24), child: Text(t('Nothing yet.'), textAlign: TextAlign.center))
                  : ListView(
                      shrinkWrap: true,
                      children: [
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
        TextButton(onPressed: notes.isEmpty ? null : _forgetAll, child: Text(t('Forget everything'))),
        TextButton(onPressed: notes.length >= maxMemoryNotes ? null : _add, child: Text(t('Add a note'))),
        TextButton(
          onPressed: memory.running || !memory.active ? null : () => memory.update(),
          child: Text(t('Learn now')),
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: Text(t('Close'))),
      ],
    );
  }
}
