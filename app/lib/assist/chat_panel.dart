// The AI chat: a conversation with a model running in Ollama on this
// computer. Answers come back as Markdown and can become a new Writer
// document or be inserted into the open one. The chats themselves (and
// saving them) are in chat_store.dart; the panel also lists them, to switch
// between, search, rename and delete them.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart';
import '../core/fonts.dart';
import '../core/look.dart';
import '../core/native.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'chat_store.dart';
import 'voice_button.dart';

class ChatPanel extends StatefulWidget {
  const ChatPanel({super.key, required this.onNewDocument, this.onInsert, this.onClose});

  /// Opens a new Writer document (core handle).
  final void Function(int handle) onNewDocument;

  /// Inserts Markdown into the current document, when there is one.
  final void Function(String markdown)? onInsert;

  final VoidCallback? onClose;

  @override
  State<ChatPanel> createState() => _ChatPanelState();
}

class _ChatPanelState extends State<ChatPanel> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _focus = FocusNode();
  final _search = TextEditingController();
  final store = ChatStore.instance;
  final settings = AssistSettings.instance;

  // Whether the list of chats is shown instead of the open chat.
  bool _showList = false;

  // The chat and revision last shown, to scroll only when they change.
  ChatSession? _shown;
  int _shownRevision = -1;

  ChatSession get session => store.current;

  @override
  void initState() {
    super.initState();
    _shown = session;
    _shownRevision = session.revision;
    store.addListener(_changed);
    settings.addListener(_changed);
  }

  @override
  void dispose() {
    store.removeListener(_changed);
    settings.removeListener(_changed);
    _input.dispose();
    _search.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    // Another chat's answer must not scroll this one.
    if (identical(_shown, session) && _shownRevision == session.revision) return;
    _shown = session;
    _shownRevision = session.revision;
    _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _send() {
    final text = _input.text;
    if (text.trim().isEmpty || session.busy) return;
    _input.clear();
    store.send(text);
    _focus.requestFocus();
  }

  void _newDocument(String markdown) {
    try {
      final r = core({'op': 'new_markdown', 'text': markdown}) as Map<String, dynamic>;
      widget.onNewDocument(r['doc'] as int);
    } on CoreError catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  void _newChat() {
    store.newChat();
    setState(() => _showList = false);
    _focus.requestFocus();
  }

  void _open(ChatSession chat) {
    store.open(chat);
    setState(() => _showList = false);
    _scrollToEnd();
    _focus.requestFocus();
  }

  Future<void> _rename(ChatSession chat) async {
    final name = await askText(context, t('Rename chat'), initial: chat.title);
    if (name != null && name != chat.title) store.rename(chat, name);
  }

  Future<void> _delete(ChatSession chat) => _confirmDelete(
        title: t('Delete this chat?'),
        message: t('"{title}" will be deleted. This cannot be undone.', {'title': chat.title}),
        action: t('Delete'),
        delete: () => store.delete(chat),
      );

  Future<void> _deleteAll() => _confirmDelete(
        title: t('Delete all chats?'),
        message: t('All chats and their saved copies will be deleted. This cannot be undone.'),
        action: t('Delete all'),
        delete: store.deleteAll,
      );

  Future<void> _confirmDelete({
    required String title,
    required String message,
    required String action,
    required void Function() delete,
  }) async {
    final sure = await showChoice<bool>(
      context,
      title: title,
      message: message,
      choices: [DialogChoice(t('Cancel'), false, primary: true), DialogChoice(action, true, destructive: true)],
    );
    if (sure != true) return;
    try {
      delete();
    } on FileSystemException catch (e) {
      if (mounted) await showError(context, t('The chat could not be deleted'), e.osError?.message ?? e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showList = _showList && settings.aiEnabled;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: Row(
              children: [
                Icon(Icons.auto_awesome_outlined, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        showList ? t('Chats') : (session.messages.isEmpty ? t('AI chat') : session.title),
                        style: theme.textTheme.titleSmall?.copyWith(fontFamilyFallback: indicFallback),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (settings.aiModel != null)
                        Text(settings.aiModel!, style: theme.textTheme.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
                if (settings.aiEnabled)
                  IconButton(
                    tooltip: showList ? t('Back to the chat') : t('Chats'),
                    icon: Icon(showList ? Icons.chat_outlined : Icons.history),
                    onPressed: () {
                      setState(() => _showList = !_showList);
                      if (!_showList) _scrollToEnd();
                    },
                  ),
                IconButton(
                  tooltip: t('New chat'),
                  icon: const Icon(Icons.add_comment_outlined),
                  onPressed: session.messages.isEmpty && !showList ? null : _newChat,
                ),
                IconButton(tooltip: t('Voice and AI settings…'), icon: const Icon(Icons.tune), onPressed: () => showAssistSettings(context)),
                if (widget.onClose != null) IconButton(tooltip: t('Close'), icon: const Icon(Icons.close), onPressed: widget.onClose),
              ],
            ),
          ),
          const Divider(height: 1),
          if (store.saveError != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                t('The chat could not be saved: {error}', {'error': store.saveError}),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          Expanded(child: showList ? _list(theme) : (settings.aiEnabled ? _conversation(theme) : _off(theme))),
          if (settings.aiEnabled && !showList) ...[const Divider(height: 1), _composer(theme)],
        ],
      ),
    );
  }

  Widget _off(ThemeData theme) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_awesome_outlined, size: 40, color: theme.colorScheme.outline),
              const SizedBox(height: 12),
              Text(
                t('The AI chat uses a model running on this computer in Ollama (ollama.com). Akshara never sends your text to the internet.'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => showAssistSettings(context), child: Text(t('Set up AI chat…'))),
            ],
          ),
        ),
      );

  Widget _list(ThemeData theme) {
    final all = store.sessions;
    final found = all.where((c) => c.matches(_search.text)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: TextField(
            controller: _search,
            style: const TextStyle(fontFamilyFallback: indicFallback),
            decoration: InputDecoration(
              hintText: t('Search chats'),
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Expanded(
          child: found.isEmpty
              ? Center(child: Text(all.isEmpty ? t('No chats yet.') : t('No chats match the search.')))
              : ListView.builder(itemCount: found.length, itemBuilder: (context, i) => _listTile(found[i])),
        ),
        // Also offered without chats when there are (unreadable) saved files.
        if (all.isNotEmpty || store.hasSavedCopies) ...[
          const Divider(height: 1),
          TextButton.icon(
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: Text(t('Delete all chats…')),
            onPressed: _deleteAll,
          ),
        ],
      ],
    );
  }

  Widget _listTile(ChatSession chat) {
    return ListTile(
      key: ValueKey(chat.id),
      dense: true,
      selected: identical(chat, session),
      title: Text(
        chat.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontFamilyFallback: indicFallback),
      ),
      subtitle: Text(chat.busy ? t('Answering…') : _when(chat.updated)),
      onTap: () => _open(chat),
      trailing: PopupMenuButton<void Function()>(
        tooltip: t('Chat options'),
        itemBuilder: (_) => [
          PopupMenuItem(value: () => _rename(chat), child: Text(t('Rename…'))),
          PopupMenuItem(value: () => _delete(chat), child: Text(t('Delete'))),
        ],
        onSelected: (action) => action(),
      ),
    );
  }

  /// The time for today's chats, the date for older ones.
  String _when(DateTime time) {
    final l = MaterialLocalizations.of(context);
    return DateUtils.isSameDay(time, DateTime.now())
        ? l.formatTimeOfDay(TimeOfDay.fromDateTime(time), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context))
        : l.formatShortDate(time);
  }

  Widget _conversation(ThemeData theme) {
    if (session.messages.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            t('Ask for a document, for example: "Write a letter to the school principal asking for two days of leave", or "Make a project plan with a flowchart".'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
        ),
      );
    }
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.all(12),
      itemCount: session.messages.length,
      itemBuilder: (context, i) => _bubble(theme, session.messages[i], last: i == session.messages.length - 1),
    );
  }

  Widget _bubble(ThemeData theme, ChatMessage m, {required bool last}) {
    final user = m.role == 'user';
    final waiting = !user && last && session.busy;
    final body = m.text.isEmpty && waiting
        ? Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 8),
            Text(t('Thinking…')),
          ])
        : SelectableText(m.text, style: const TextStyle(fontFamilyFallback: indicFallback));
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        constraints: const BoxConstraints(maxWidth: 560),
        decoration: BoxDecoration(
          color: user ? theme.colorScheme.primaryContainer : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(10),
          border: user ? null : Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (m.text.isNotEmpty || waiting) body,
            if (m.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(m.error!, style: TextStyle(color: theme.colorScheme.error)),
              ),
            if (!user && m.text.isNotEmpty && !waiting)
              Wrap(
                spacing: 4,
                children: [
                  TextButton.icon(
                    icon: const Icon(Icons.note_add_outlined, size: 18),
                    label: Text(t('New document')),
                    onPressed: () => _newDocument(m.text),
                  ),
                  if (widget.onInsert != null)
                    TextButton.icon(
                      icon: const Icon(Icons.input, size: 18),
                      label: Text(t('Insert into document')),
                      onPressed: () => widget.onInsert!(m.text),
                    ),
                  IconButton(
                    tooltip: t('Copy'),
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () => Clipboard.setData(ClipboardData(text: m.text)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _composer(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.enter): _send},
              child: TextField(
                controller: _input,
                focusNode: _focus,
                minLines: 1,
                maxLines: 6,
                style: const TextStyle(fontFamilyFallback: indicFallback),
                decoration: InputDecoration(
                  hintText: t('Message (Enter to send, Shift+Enter for a new line)'),
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
          ),
          VoiceButton(
            showLanguage: false,
            onText: (text) {
              final v = _input.value;
              final at = v.selection.isValid ? v.selection.end : v.text.length;
              final before = v.text.substring(0, at);
              final insert = (before.isEmpty || before.endsWith(' ') || before.endsWith('\n')) ? text : ' $text';
              _input.value = TextEditingValue(
                text: before + insert + v.text.substring(at),
                selection: TextSelection.collapsed(offset: at + insert.length),
              );
              _focus.requestFocus();
            },
          ),
          session.busy
              ? IconButton(tooltip: t('Stop'), icon: const Icon(Icons.stop_circle_outlined), onPressed: store.stop)
              : IconButton(tooltip: t('Send'), icon: const Icon(Icons.send), onPressed: _send),
        ],
      ),
    );
  }
}
