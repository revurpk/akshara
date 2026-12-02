// The AI chat: a conversation with a model running in Ollama on this
// computer. Answers come back as Markdown and can become a new Writer
// document or be inserted into the open one. The chats themselves (and
// saving them) are in chat_store.dart; the panel also lists them, to switch
// between, search, rename and delete them. "@name" in a message attaches a
// file (see chat_files.dart); while a name is typed, files are suggested.

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart';
import '../core/fonts.dart';
import '../core/look.dart';
import '../core/native.dart';
import '../core/paths.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'chat_files.dart';
import 'chat_store.dart';
import 'model_parameters.dart';
import 'summary.dart';
import 'voice_button.dart';

class ChatPanel extends StatefulWidget {
  const ChatPanel({super.key, required this.onNewDocument, this.onInsert, this.onClose, this.folder});

  /// Opens a new Writer document (core handle).
  final void Function(int handle) onNewDocument;

  /// Inserts Markdown into the current document, when there is one.
  final void Function(String text, {required bool plain})? onInsert;

  final VoidCallback? onClose;

  /// The folder of the open document, where "@name" looks first.
  final String? folder;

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

  // Reads the files of the message that is being sent.
  ChatFileReader? _reading;

  // Summarises a file that was read.
  Summarizer? _summarizer;

  // What is being read or summarised.
  String? _progress;

  // Why the message was not sent.
  String? _problem;

  // Files for the "@name" before the cursor, for this text, and the one
  // that Enter chooses.
  List<FileSuggestion> _suggestions = const [];
  int _suggested = 0;
  String? _typed;

  // The chat and revision last shown, to scroll only when they change.
  ChatSession? _shown;
  int _shownRevision = -1;

  ChatSession get session => store.current;

  @override
  void initState() {
    super.initState();
    _shown = session;
    _shownRevision = session.revision;
    _input.addListener(_edited);
    store.addListener(_changed);
    settings.addListener(_changed);
  }

  @override
  void dispose() {
    store.removeListener(_changed);
    settings.removeListener(_changed);
    _reading?.cancel();
    _summarizer?.cancel();
    _input.dispose();
    _search.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (session.returned case final returned? when _reading == null) {
      session.returned = null;
      // Not over a new message. Changing the text removes the problem.
      if (_input.text.trim().isEmpty) _input.text = returned.text;
      _problem = returned.reason;
    }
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

  Future<void> _send() async {
    final text = _input.text, chat = session, model = settings.aiModel;
    if (text.trim().isEmpty || chat.busy || _reading != null) return;
    String? problem;
    try {
      final files = <ChatFile>[];
      final found = findMentions(text, folder: widget.folder);
      if (found.isNotEmpty && model != null) {
        final reader = _startReading();
        var size = 0;
        for (final f in found) {
          final file = await reader.read(f.name, f.path, pages: f.pages, images: f.images);
          size += file.size;
          // Before the next files use up the memory.
          if (size > maxChatFiles) throw ChatFileError(chatTooLong());
          files.add(file);
        }
        // The files were prepared for that model, and the user may not want
        // another one to have them.
        if (settings.aiModel != model) problem = t('The model was changed. Send the message again.');
      }
      problem ??= store.send(text, files: files, chat: chat);
      if (mounted && problem == null) _input.clear();
    } on ChatFileCancelled {
      // The message stays in the box.
    } on ChatFileError catch (e) {
      problem = e.message;
    } finally {
      _stopReading(problem);
    }
  }

  ChatFileReader _startReading() {
    final reader = ChatFileReader(
      url: settings.aiUrl,
      model: settings.aiModel,
      ocrModel: settings.ocrModel,
      ocrCloud: settings.ocrModel == null ? settings.aiModelIsCloud : settings.ocrModelIsCloud,
      onPage: (page, last) {
        _showProgress(t('Reading page {n} (last: {last})…', {'n': page, 'last': last}));
      },
    );
    setState(() {
      _reading = reader;
      _problem = null;
    });
    return reader;
  }

  void _stopReading(String? problem) {
    if (!mounted) return;
    setState(() {
      _reading = null;
      _summarizer = null;
      _progress = null;
      _problem = problem;
    });
    _focus.requestFocus();
  }

  void _showProgress(String text) {
    if (mounted) setState(() => _progress = text);
  }

  /// Shows the text of the PDF files that the message names. The model of
  /// the chat does not get it. Stopping keeps the pages read so far.
  Future<void> _extract() async {
    final text = _input.text, chat = session;
    if (chat.busy || _reading != null) return;
    final names = <String>[], parts = <String>[];
    String? problem;
    try {
      final found = findMentions(text, folder: widget.folder).where((f) => extensionOf(f.path) == 'pdf').toList();
      if (found.isEmpty) throw ChatFileError(t('Name a PDF file first, for example {example}.', {'example': '@book.pdf#1-5'}));
      final reader = _startReading();
      for (final f in found) {
        final pdf = await reader.readPages(f.name, f.path, pages: f.pages);
        if (pdf.pages.isNotEmpty) {
          names.add(f.name);
          parts.add('${found.length > 1 ? '${f.name}\n\n' : ''}${describePages(pdf)}');
        } else if (pdf.error case final error?) {
          problem = error;
        }
        if (pdf.stopped) break;
      }
    } on ChatFileCancelled {
      // Keeps the files read so far.
    } on ChatFileError catch (e) {
      problem = e.message;
    } finally {
      // Also if the panel was closed.
      if (parts.isNotEmpty) {
        final request = t('Extract text: {files}', {'files': names.map((n) => mentionOf(n) ?? n).join(' ')});
        store.addResult(chat, request, parts.join('\n\n'), aside: true);
        if (mounted && problem == null && _input.text == text) _input.clear();
      }
      _stopReading(problem);
    }
  }

  /// Summarises each PDF file that the message names, as the rest of the
  /// message asks. If it is not finished, the user sees the finished parts.
  Future<void> _summarize() async {
    final text = _input.text, chat = session, model = settings.aiModel;
    if (chat.busy || _reading != null) return;
    final options = settings.aiOptions, allowCloud = settings.aiModelIsCloud, url = settings.aiUrl;
    String? problem;
    try {
      final found = findMentions(text, folder: widget.folder);
      if (found.isEmpty) throw ChatFileError(t('Name a PDF file first, for example {example}.', {'example': '@book.pdf#1-5'}));
      if (found.any((f) => extensionOf(f.path) != 'pdf')) throw ChatFileError(t('Only PDF files can be summarised like this. Remove the other files.'));
      if (model == null) throw ChatFileError(t('Choose a model in Voice and AI settings first.'));
      final reader = _startReading();
      for (final f in found) {
        final pdf = await reader.readPages(f.name, f.path, pages: f.pages, anyModel: true);
        // A summary of only a part would look like one of everything.
        if (pdf.error case final error?) throw ChatFileError(error);
        if (pdf.stopped) throw ChatFileCancelled();
        final summarizer = _summarizer = Summarizer(
          url: url,
          model: model,
          options: options,
          allowCloud: allowCloud,
          request: withoutMentions(text).isEmpty ? '' : text.trim(),
          onPart: (part, parts) => _showProgress(t('Summarising part {n} of {count}…', {'n': part, 'count': parts})),
        )..onCombine = () => _showProgress(t('Combining the summaries…'));
        final summary = await summarizer.summarize(pdf);
        final request = t('Summarise: {files}', {'files': withoutMentions(text).isEmpty ? mentionOf(f.name) ?? f.name : text.trim()});
        // Also if the panel was closed.
        if (summary.text != null) {
          store.addResult(chat, request, describeSummary(pdf, summary, model), aside: false, cutOff: summary.cutOff);
          continue;
        }
        final parts = describeParts(pdf, summary);
        if (parts.isNotEmpty) store.addResult(chat, request, parts, aside: true);
        if (summary.error case final error?) throw ChatFileError(error);
        throw ChatFileCancelled();
      }
      if (mounted && _input.text == text) _input.clear();
    } on ChatFileCancelled {
      // The message stays in the box, to go on later.
    } on ChatFileError catch (e) {
      problem = e.message;
    } finally {
      _stopReading(problem);
    }
  }

  void _stop() {
    final reading = _reading;
    if (reading != null) {
      reading.cancel();
      _summarizer?.cancel();
    } else {
      store.stop();
    }
  }

  /// The text before the cursor; null while text is selected.
  String? get _beforeCursor {
    final v = _input.value;
    return v.selection.isValid && v.selection.isCollapsed ? v.text.substring(0, v.selection.end) : null;
  }

  /// Looks for files when the "@name" before the cursor changes.
  Future<void> _edited() async {
    final before = _beforeCursor;
    final typed = before == null ? null : typedMention(before);
    if (typed == _typed) return;
    _typed = typed;
    setState(() => _problem = null);
    final found = typed == null ? const <FileSuggestion>[] : await suggestFiles(typed, folder: widget.folder);
    if (!mounted || typed != _typed) return;
    setState(() {
      _suggestions = found;
      _suggested = 0;
    });
  }

  void _hideSuggestions() => setState(() => _suggestions = const []);

  void _moveSuggestion(int by) => setState(() => _suggested = (_suggested + by) % _suggestions.length);

  void _accept(FileSuggestion s) {
    final before = _beforeCursor;
    if (before == null || typedMention(before) == null) return;
    final done = completeMention(before, s);
    _hideSuggestions();
    _input.value = TextEditingValue(
      text: done + _input.text.substring(before.length),
      selection: TextSelection.collapsed(offset: done.length),
    );
    _focus.requestFocus();
  }

  Future<void> _attach() async {
    final path = await showDialog<String>(
      context: context,
      builder: (_) => FileDialog(title: t('Attach a file'), startDir: widget.folder ?? documentsDirectory()),
    );
    if (path == null || !mounted) return;
    final mention = mentionOf(path);
    if (mention == null) {
      setState(() => _problem = t('This file name cannot be used. Rename the file first.'));
    } else {
      _insertText('$mention ');
    }
  }

  /// Inserts text at the cursor, with a space before it if needed.
  void _insertText(String text) {
    final v = _input.value;
    final at = v.selection.isValid ? v.selection.end : v.text.length;
    final before = v.text.substring(0, at);
    final insert = (before.isEmpty || before.endsWith(' ') || before.endsWith('\n')) ? text : ' $text';
    _input.value = TextEditingValue(
      text: before + insert + v.text.substring(at),
      selection: TextSelection.collapsed(offset: at + insert.length),
    );
    _focus.requestFocus();
  }

  void _newDocument(String text, {required bool plain}) {
    try {
      final r = core({'op': plain ? 'new_text' : 'new_markdown', 'text': text}) as Map<String, dynamic>;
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
            [
              t('Ask for a document, for example: "Write a letter to the school principal asking for two days of leave", or "Make a project plan with a flowchart".'),
              t('Type @ and a file name to give the model a document, picture, recording or video, for example: "Summarise @report.odt".'),
            ].join('\n\n'),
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

  /// Laying out a whole book would take very long.
  static const _maxShown = 20000;

  static String _start(String text) {
    if (text.length <= _maxShown) return text;
    final line = text.lastIndexOf('\n', _maxShown);
    return '${text.substring(0, line > 0 ? line : _maxShown)}\n…';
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
        : SelectableText(m.aside ? _start(m.text) : m.text, style: const TextStyle(fontFamilyFallback: indicFallback));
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
            for (final f in m.files) _file(theme, f),
            if (m.thinking.isNotEmpty) _Thinking(key: ObjectKey(m), text: m.thinking),
            if (m.text.isNotEmpty || waiting) body,
            if (m.aside && !user)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  [
                    if (m.text.length > _maxShown) t('Only the beginning is shown. Copy the text or open it as a new document to see all of it.'),
                    t('The model does not get this text. To ask about it, name the file with @ again.'),
                  ].join('\n'),
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            if (m.cutOff)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  t('The answer ended early: it reached its longest length, or the context is full.'),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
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
                    onPressed: () => _newDocument(m.text, plain: m.aside),
                  ),
                  if (widget.onInsert != null)
                    TextButton.icon(
                      icon: const Icon(Icons.input, size: 18),
                      label: Text(t('Insert into document')),
                      onPressed: () => widget.onInsert!(m.text, plain: m.aside),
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

  Widget _file(ThemeData theme, ChatFile f) => Tooltip(
        message: f.name,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                switch (f.kind) {
                  ChatFileKind.text => iconForExtension(extensionOf(f.name)),
                  ChatFileKind.picture => Icons.image_outlined,
                  ChatFileKind.audio => Icons.audiotrack_outlined,
                  ChatFileKind.video => Icons.movie_outlined,
                },
                size: 16,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  [
                    baseName(f.name),
                    if (f.note case final note? when note.isNotEmpty) note,
                    if (f.expired) t('no longer attached'),
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(fontFamilyFallback: indicFallback),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      );

  Widget _composer(ThemeData theme) {
    final problem = _problem;
    final reading = _reading != null;
    final suggesting = _suggestions.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (settings.aiModelIsCloud || settings.ocrModelIsCloud)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Icon(Icons.cloud_outlined, size: 16, color: theme.colorScheme.error),
                  const SizedBox(width: 6),
                  Expanded(child: Text(settings.aiModelIsCloud ? cloudWarning() : ocrCloudWarning(), style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error))),
                ],
              ),
            ),
          if (problem != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(problem, style: TextStyle(color: theme.colorScheme.error, fontFamilyFallback: indicFallback)),
            ),
          if (suggesting) _suggestionList(theme),
          ValueListenableBuilder(
            valueListenable: _input,
            builder: (context, value, _) => mayNamePdf(value.text) && !reading && !session.busy
                ? Wrap(
                    children: [
                      Tooltip(
                        message: t('Show the text of the PDF file. Scanned pages are read by a model, one at a time.'),
                        child: TextButton.icon(
                          icon: const Icon(Icons.document_scanner_outlined, size: 18),
                          label: Text(t('Extract text')),
                          onPressed: _extract,
                        ),
                      ),
                      Tooltip(
                        message: t('Summarise the whole PDF file, in parts if it is long. You can add what matters to you or the language.'),
                        child: TextButton.icon(
                          icon: const Icon(Icons.summarize_outlined, size: 18),
                          label: Text(t('Summarise')),
                          onPressed: _summarize,
                        ),
                      ),
                    ],
                  )
                : const SizedBox.shrink(),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.enter): suggesting ? () => _accept(_suggestions[_suggested]) : _send,
                    if (suggesting) ...{
                      const SingleActivator(LogicalKeyboardKey.tab): () => _accept(_suggestions[_suggested]),
                      const SingleActivator(LogicalKeyboardKey.arrowDown): () => _moveSuggestion(1),
                      const SingleActivator(LogicalKeyboardKey.arrowUp): () => _moveSuggestion(-1),
                      const SingleActivator(LogicalKeyboardKey.escape): _hideSuggestions,
                    },
                  },
                  child: TextField(
                    controller: _input,
                    focusNode: _focus,
                    readOnly: reading,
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
                  // Not while the message is being sent.
                  if (_reading == null) _insertText(text);
                },
              ),
              session.busy || reading
                  ? IconButton(tooltip: t('Stop'), icon: const Icon(Icons.stop_circle_outlined), onPressed: _stop)
                  : IconButton(tooltip: t('Send'), icon: const Icon(Icons.send), onPressed: _send),
            ],
          ),
          Row(
            children: [
              IconButton(
                tooltip: t('Attach a file'),
                icon: const Icon(Icons.attach_file, size: 20),
                visualDensity: VisualDensity.compact,
                onPressed: reading ? null : _attach,
              ),
              Expanded(
                child: reading
                    ? Text(_progress ?? t('Reading files…'), style: theme.textTheme.bodySmall)
                    : _contextUse(theme),
              ),
              IconButton(
                tooltip: t('Model parameters…'),
                icon: const Icon(Icons.psychology_outlined, size: 20),
                visualDensity: VisualDensity.compact,
                onPressed: () => showModelParameters(context),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _suggestionList(ThemeData theme) => Container(
        margin: const EdgeInsets.only(bottom: 4),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          border: Border.all(color: theme.colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            for (final (i, s) in _suggestions.indexed)
              InkWell(
                onTap: () => _accept(s),
                child: Container(
                  color: i == _suggested ? theme.colorScheme.secondaryContainer : null,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  child: Row(
                    children: [
                      Icon(s.isFolder ? Icons.folder_outlined : iconForExtension(extensionOf(s.name)), size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          s.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontFamilyFallback: indicFallback),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );

  /// How much of the context the chat used, as of its last answer.
  Widget _contextUse(ThemeData theme) {
    final last = session.measured;
    final style = theme.textTheme.bodySmall;
    final tokens = last?.tokens, size = last?.context;
    if (tokens == null) {
      return Text(t('Context used: shown after an answer'), style: style, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    if (size == null) return Text(t('Context used: {used} tokens', {'used': tokens}), style: style);
    final part = (tokens / size).clamp(0.0, 1.0);
    final full = part >= 0.9;
    final color = full ? theme.colorScheme.error : null;
    return Tooltip(
      message: full
          ? t('The context is almost full. After that, Ollama leaves out the oldest messages, and chats with files are not answered. Start a new chat, or set a larger context size in the model parameters.')
          : t('As of the last answer. When the context is full, Ollama leaves out the oldest messages, and chats with files are not answered.'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t('Context used: {percent}% ({used} of {size} tokens)', {'percent': (part * 100).round(), 'used': tokens, 'size': size}),
            style: style?.copyWith(color: color),
          ),
          const SizedBox(height: 3),
          LinearProgressIndicator(value: part, minHeight: 3, color: color),
        ],
      ),
    );
  }
}

/// What the model thought, shown when clicked.
class _Thinking extends StatefulWidget {
  const _Thinking({super.key, required this.text});

  final String text;

  @override
  State<_Thinking> createState() => _ThinkingState();
}

class _ThinkingState extends State<_Thinking> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = theme.colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _open = !_open),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_open ? Icons.expand_less : Icons.expand_more, size: 18, color: color),
              Text(t('Thinking'), style: theme.textTheme.bodySmall?.copyWith(color: color)),
            ],
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SelectableText(
              widget.text,
              style: theme.textTheme.bodySmall?.copyWith(color: color, fontFamilyFallback: indicFallback),
            ),
          ),
      ],
    );
  }
}
