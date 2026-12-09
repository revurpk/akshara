// The AI chats: each ChatSession is one conversation with its own running
// answer, and ChatStore keeps the list, the open chat and the saved copies.
//
// Every chat is saved as its own file, <settings>/chats/<id>.json, when a
// message is sent, an answer ends or the chat is renamed. The text of attached
// files is saved too, but not their pictures and audio. Saving can be
// turned off (AssistSettings.saveChats); chats then live in memory only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/file_dialog.dart' show baseName;
import '../core/native.dart';
import '../core/paths.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'chat_files.dart';
import 'memory.dart';
import 'summary.dart';

String chatTooLong() => t('The chat with its files is too long. Start a new chat or use smaller files.');

class ChatMessage {
  ChatMessage(this.role, this.text, {this.error, this.files = const [], this.aside = false});

  /// Reads a saved message; throws if it is not one.
  factory ChatMessage._fromJson(Map<String, dynamic> data) {
    final role = data['role'] as String;
    if (role != 'user' && role != 'assistant') throw const FormatException('unknown role');
    final files = (data['files'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
    return ChatMessage(role, data['text'] as String, error: data['error'] as String?, files: files.map(ChatFile.fromJson).toList(), aside: data['aside'] == true)
      ..thinking = data['thinking'] as String? ?? ''
      ..tokens = data['tokens'] as int?
      ..context = data['context'] as int?
      ..cutOff = data['cut_off'] == true;
  }

  final String role; // 'user' or 'assistant'
  String text;
  String? error;

  /// Files sent with a message.
  final List<ChatFile> files;

  /// Plain text that is only for the user. It is not sent to the model:
  /// the text of a long PDF file would push everything else out of the
  /// context.
  final bool aside;

  /// What the model thought before its answer. It is not sent again.
  String thinking = '';

  /// How many tokens the chat had with this answer, and the size of the
  /// context it was written with, if Ollama said so.
  int? tokens;
  int? context;

  /// Whether the answer ended early, at its longest length or a full context.
  bool cutOff = false;

  bool get isEmpty => text.isEmpty && thinking.isEmpty && error == null;

  Map<String, dynamic> _toJson() => {
        'role': role,
        'text': text,
        'error': ?error,
        if (files.isNotEmpty) 'files': [for (final f in files) f.toJson()],
        if (thinking.isNotEmpty) 'thinking': thinking,
        'tokens': ?tokens,
        'context': ?context,
        if (cutOff) 'cut_off': true,
        if (aside) 'aside': true,
      };
}

/// One conversation. Change it through [ChatStore].
class ChatSession {
  ChatSession._(this.id, this.updated);

  factory ChatSession._create() {
    final now = DateTime.now();
    final random = Random.secure().nextInt(1 << 32).toRadixString(36);
    return ChatSession._('${now.microsecondsSinceEpoch.toRadixString(36)}-$random', now);
  }

  /// Also the file name; only ever generated here or matched by [_fileName].
  final String id;

  /// When it was started, in microseconds, from [id]; 0 if it does not say.
  int get _started => int.tryParse(id.split('-').first, radix: 36) ?? 0;
  final List<ChatMessage> messages = [];

  /// When the last message was sent or answered.
  DateTime updated;

  /// Counts changes to the messages, so a panel can tell whether this chat
  /// or another one changed.
  int revision = 0;

  String? _title;
  bool _deleted = false;
  int? _job;
  Timer? _poll;

  /// A message that was taken back because it did not fit into the context,
  /// and why. The chat panel shows both and then removes them.
  ({String text, String reason})? returned;

  /// Whether an answer is being written.
  bool get busy => _job != null;

  /// The last answer whose use of the context is known.
  ChatMessage? get measured {
    for (final m in messages.reversed) {
      if (m.tokens != null) return m;
    }
    return null;
  }

  /// The name given by the user, or else the first line of the first message.
  String get title {
    final given = _title;
    if (given != null) return given;
    for (final m in messages) {
      if (m.role == 'user') return _shorten(m.text);
    }
    return t('New chat');
  }

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    return q.isEmpty || title.toLowerCase().contains(q) || messages.any((m) => m.text.toLowerCase().contains(q));
  }

  Map<String, dynamic> _toJson() => {
        'version': 1,
        'title': ?_title,
        'updated': updated.millisecondsSinceEpoch,
        'messages': [
          for (final m in messages)
            if (!m.isEmpty) m._toJson(),
        ],
      };

  /// Reads a saved chat; throws if it is not one.
  static ChatSession _fromJson(String id, Map<String, dynamic> data) {
    final chat = ChatSession._(id, DateTime.fromMillisecondsSinceEpoch(data['updated'] as int));
    final title = data['title'] as String?;
    chat._title = title == null || title.trim().isEmpty ? null : _shorten(title);
    for (final m in (data['messages'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      chat.messages.add(ChatMessage._fromJson(m));
    }
    if (chat.messages.isEmpty) throw const FormatException('empty chat');
    return chat;
  }

  /// Stops the answer without saving; keeps what was already written.
  void _cancel() {
    final job = _job;
    if (job == null) return;
    try {
      core({'op': 'ai.cancel', 'job': job});
    } catch (_) {}
    _finish();
    if (messages.last.isEmpty) messages.removeLast();
    revision++;
  }

  void _finish() {
    _poll?.cancel();
    _poll = null;
    _job = null;
  }
}

/// The first line, at most 80 characters (whole Indic letters, not code units).
String _shorten(String text) => text.trim().split('\n').first.trim().characters.take(80).toString();

final _fileName = RegExp(r'^([0-9a-z]{1,20}-[0-9a-z]{1,10})\.json(\.tmp)?$');

/// Larger files are not read (one answer is at most 16 MiB).
const _maxFileBytes = 64 << 20;

/// All chats and the open one, shared by every chat panel.
class ChatStore extends ChangeNotifier {
  ChatStore._();

  static final ChatStore instance = ChatStore._();

  List<ChatSession>? _loaded;
  ChatSession _current = ChatSession._create();
  String? _saveError;

  /// The open chat. A new chat joins [sessions] with its first message.
  ChatSession get current => _current;

  /// Why the last save failed, or null.
  String? get saveError => _saveError;

  /// All chats with messages, the most recently used first. The saved ones
  /// are read the first time this is called.
  List<ChatSession> get sessions => List.unmodifiable(_sessions..sort(_latestFirst));

  /// Saved times only have milliseconds, so chats changed in the same one
  /// are in the order they were started.
  static int _latestFirst(ChatSession a, ChatSession b) {
    final byTime = b.updated.compareTo(a.updated);
    return byTime != 0 ? byTime : b._started.compareTo(a._started);
  }

  List<ChatSession> get _sessions => _loaded ??= AssistSettings.instance.saveChats ? _read() : [];

  Directory get _dir => Directory('${settingsDirectory()}${Platform.pathSeparator}chats');

  File _file(ChatSession chat) => File('${_dir.path}${Platform.pathSeparator}${chat.id}.json');

  /// The chat files (and leftovers of interrupted saves); nothing else.
  List<File> _files() {
    if (!_dir.existsSync()) return [];
    return [
      for (final f in _dir.listSync(followLinks: false))
        if (f is File && _fileName.hasMatch(baseName(f.path))) f,
    ];
  }

  List<ChatSession> _read() {
    final out = <ChatSession>[];
    final List<File> files;
    try {
      files = _files();
    } on FileSystemException {
      return out;
    }
    for (final f in files) {
      final name = _fileName.firstMatch(baseName(f.path))!;
      if (name.group(2) != null) continue;
      try {
        if (f.lengthSync() > _maxFileBytes) continue;
        out.add(ChatSession._fromJson(name.group(1)!, jsonDecode(f.readAsStringSync()) as Map<String, dynamic>));
      } catch (_) {
        // A damaged file is left alone; "Delete all chats" removes it.
      }
    }
    return out;
  }

  void _save(ChatSession chat) {
    if (!AssistSettings.instance.saveChats || chat.messages.isEmpty) return;
    try {
      _dir.createSync(recursive: true);
      final file = _file(chat);
      final tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(chat._toJson()), flush: true);
      tmp.renameSync(file.path);
      _saveError = null;
    } on FileSystemException catch (e) {
      _saveError = e.osError?.message ?? e.message;
    }
  }

  static void _deleteFile(File f) {
    if (f.existsSync()) f.deleteSync();
  }

  /// Opens an empty chat. The previous one stays in [sessions] and goes on
  /// with its answer.
  void newChat() {
    if (_current.messages.isEmpty) return;
    _current = ChatSession._create();
    notifyListeners();
  }

  void open(ChatSession chat) {
    if (!_sessions.contains(chat)) return;
    _current = chat;
    notifyListeners();
  }

  /// Renames a chat; an empty name goes back to the automatic one.
  void rename(ChatSession chat, String name) {
    if (!_sessions.contains(chat)) return;
    final title = _shorten(name);
    chat._title = title.isEmpty ? null : title;
    _save(chat);
    notifyListeners();
  }

  /// Deletes a chat and its saved copy. If the file cannot be deleted, the
  /// chat stays in the list and the [FileSystemException] is thrown.
  void delete(ChatSession chat) {
    chat._cancel();
    try {
      final file = _file(chat);
      _deleteFile(File('${file.path}.tmp'));
      _deleteFile(file);
      _sessions.remove(chat);
      chat._deleted = true;
      MemoryStore.instance.chatDeleted(chat.id);
      if (identical(chat, _current)) _current = ChatSession._create();
    } finally {
      notifyListeners();
    }
  }

  /// Deletes every chat and all saved copies, also unreadable ones. Goes on
  /// after a failure and then throws the first [FileSystemException].
  void deleteAll() {
    FileSystemException? failed;
    for (final chat in [..._sessions]) {
      try {
        delete(chat);
      } on FileSystemException catch (e) {
        failed ??= e;
      }
    }
    try {
      _deleteSavedCopies();
    } on FileSystemException catch (e) {
      failed ??= e;
    }
    _saveError = null;
    forgetPdfWork();
    notifyListeners();
    if (failed != null) throw failed;
  }

  void _deleteSavedCopies() {
    FileSystemException? failed;
    for (final f in _files()) {
      try {
        _deleteFile(f);
      } on FileSystemException catch (e) {
        failed ??= e;
      }
    }
    if (failed != null) throw failed;
  }

  /// Whether there are saved copies that [setSaving] (false) would delete.
  bool get hasSavedCopies {
    try {
      return _files().isNotEmpty;
    } on FileSystemException {
      return true;
    }
  }

  /// Turns saving on (and saves the chats in memory) or off (and deletes the
  /// saved copies; the chats stay in memory). Saving stays on and a
  /// [FileSystemException] is thrown if a copy cannot be deleted.
  void setSaving(bool on) {
    final settings = AssistSettings.instance;
    if (on == settings.saveChats) return;
    final chats = _sessions; // read them before their files go
    if (on) {
      settings.saveChats = true;
      chats.forEach(_save);
    } else {
      _deleteSavedCopies();
      settings.saveChats = false;
      _saveError = null;
    }
    notifyListeners();
  }

  /// Sends a message with its files in [chat], by default the open one.
  /// Returns why it could not be sent, or null; other problems, such as
  /// Ollama not running, become part of the chat.
  String? send(String text, {List<ChatFile> files = const [], ChatSession? chat}) {
    final to = chat ?? _current;
    final s = AssistSettings.instance;
    if (to.busy || to._deleted || text.trim().isEmpty) return null;
    MemoryStore.instance.userActive();
    final message = ChatMessage('user', text.trim(), files: files);
    final reply = ChatMessage('assistant', '');
    final model = s.aiModel;
    if (model == null) {
      reply.error = t('Choose a model in Voice and AI settings first.');
    } else {
      final history = [
        for (final m in [...to.messages, message])
          if (m.error == null && m.text.isNotEmpty && !m.aside)
            {
              'role': m.role,
              'content': m.text,
              if (m.files.isNotEmpty) 'files': [for (final f in m.files) f.request],
            },
      ];
      try {
        final r = core({
          'op': 'ai.chat', 'url': s.aiUrl, 'model': model, 'messages': history, //
          'options': s.aiOptions, 'allow_cloud': s.aiModelIsCloud,
          // Empty for cloud models: the notes stay on this computer.
          'memory': MemoryStore.instance.forChat,
          // A model would make up what Ollama leaves out of a file.
          'whole': history.any((m) => m.containsKey('files')),
        }) as Map<String, dynamic>;
        to._job = r['job'] as int;
        to._poll = Timer.periodic(const Duration(milliseconds: 120), (_) => _tick(to, reply));
      } on CoreError catch (e) {
        // Kept out of the chat, where it would make every later message
        // fail too.
        if (e.kind == 'limit') return chatTooLong();
        reply.error = e.message;
      }
    }
    if (!_sessions.contains(to)) _sessions.add(to);
    to.messages.addAll([message, reply]);
    _changed(to);
    return null;
  }

  /// Adds a request and its result, which did not come from [send].
  /// See [ChatMessage.aside].
  void addResult(ChatSession chat, String request, String result, {required bool aside, bool cutOff = false}) {
    if (chat._deleted) return;
    if (!_sessions.contains(chat)) _sessions.add(chat);
    final messages = [
      ChatMessage('user', request, aside: aside),
      ChatMessage('assistant', result, aside: aside)..cutOff = cutOff,
    ];
    // An answer that is being written stays the last message.
    chat.messages.insertAll(chat.busy ? chat.messages.length - 2 : chat.messages.length, messages);
    _changed(chat);
  }

  void _tick(ChatSession chat, ChatMessage reply) {
    final job = chat._job;
    if (job == null) return;
    final before = reply.text.length + reply.thinking.length;
    try {
      final r = core({'op': 'ai.poll', 'job': job}) as Map<String, dynamic>;
      reply.text = r['text'] as String;
      reply.thinking = r['thinking'] as String;
      if (r['done'] == true) {
        reply.tokens = r['tokens'] as int?;
        reply.context = r['context'] as int?;
        reply.cutOff = r['cut_off'] as bool;
        reply.error = r['error'] as String?;
        chat._finish();
        if (r['too_long'] == true) {
          _takeBack(chat, reply);
          return;
        }
      }
    } on CoreError catch (e) {
      reply.error = e.message;
      chat._finish();
    }
    if (!chat.busy) {
      _changed(chat);
    } else if (reply.text.length + reply.thinking.length != before) {
      chat.revision++;
      notifyListeners();
    }
  }

  /// Removes [reply] and its message. In the chat, the message would make
  /// every later one fail too.
  void _takeBack(ChatSession chat, ChatMessage reply) {
    final at = chat.messages.indexOf(reply);
    chat.returned = (
      text: chat.messages[at - 1].text,
      reason: '${t('This chat with its files does not fit into the context, so it was not answered. Choose fewer pages, set a larger context size in the model parameters, start a new chat, or use Summarise for PDF files.')} (${reply.error})',
    );
    chat.messages.removeRange(at - 1, at + 1);
    if (chat.messages.isEmpty) {
      _sessions.remove(chat);
      try {
        _deleteFile(_file(chat));
      } on FileSystemException catch (e) {
        _saveError = e.osError?.message ?? e.message;
      }
      chat.revision++;
      notifyListeners();
    } else {
      _changed(chat);
    }
  }

  /// Stops the answer in the open chat.
  void stop() {
    if (!_current.busy) return;
    _current._cancel();
    _changed(_current);
  }

  void _changed(ChatSession chat) {
    chat.updated = DateTime.now();
    chat.revision++;
    _save(chat);
    notifyListeners();
    MemoryStore.instance.chatsChanged();
  }

  /// Forgets what is in memory and reads the saved chats again, as a restart
  /// of the app does.
  @visibleForTesting
  void reload() {
    for (final chat in _loaded ?? const <ChatSession>[]) {
      chat._cancel();
    }
    _loaded = null;
    _saveError = null;
    _current = ChatSession._create();
    notifyListeners();
  }
}
