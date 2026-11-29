// The AI chats: each ChatSession is one conversation with its own running
// answer, and ChatStore keeps the list, the open chat and the saved copies.
//
// Every chat is saved as its own file, <settings>/chats/<id>.json, when a
// message is sent, an answer ends or the chat is renamed. Saving can be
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

class ChatMessage {
  ChatMessage(this.role, this.text, {this.error});

  final String role; // 'user' or 'assistant'
  String text;
  String? error;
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
  final List<ChatMessage> messages = [];

  /// When the last message was sent or answered.
  DateTime updated;

  /// Counts changes to the messages, so a panel can tell whether this chat
  /// or another one changed.
  int revision = 0;

  String? _title;
  int? _job;
  Timer? _poll;

  /// Whether an answer is being written.
  bool get busy => _job != null;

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
            if (m.text.isNotEmpty || m.error != null) {'role': m.role, 'text': m.text, 'error': ?m.error},
        ],
      };

  /// Reads a saved chat; throws if it is not one.
  static ChatSession _fromJson(String id, Map<String, dynamic> data) {
    final chat = ChatSession._(id, DateTime.fromMillisecondsSinceEpoch(data['updated'] as int));
    final title = data['title'] as String?;
    chat._title = title == null || title.trim().isEmpty ? null : _shorten(title);
    for (final m in (data['messages'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final role = m['role'] as String;
      if (role != 'user' && role != 'assistant') throw const FormatException('unknown role');
      chat.messages.add(ChatMessage(role, m['text'] as String, error: m['error'] as String?));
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
    if (messages.last.text.isEmpty && messages.last.error == null) messages.removeLast();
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
  List<ChatSession> get sessions => List.unmodifiable(_sessions..sort((a, b) => b.updated.compareTo(a.updated)));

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

  /// Sends a message in the open chat.
  void send(String text) {
    final chat = _current;
    final s = AssistSettings.instance;
    if (chat.busy || text.trim().isEmpty) return;
    if (!_sessions.contains(chat)) _sessions.add(chat);
    chat.messages.add(ChatMessage('user', text.trim()));
    final history = [
      for (final m in chat.messages)
        if (m.error == null && m.text.isNotEmpty) {'role': m.role, 'content': m.text},
    ];
    final reply = ChatMessage('assistant', '');
    chat.messages.add(reply);
    final model = s.aiModel;
    if (model == null) {
      reply.error = t('Choose a model in Voice and AI settings first.');
    } else {
      try {
        final r = core({'op': 'ai.chat', 'url': s.aiUrl, 'model': model, 'messages': history}) as Map<String, dynamic>;
        chat._job = r['job'] as int;
        chat._poll = Timer.periodic(const Duration(milliseconds: 120), (_) => _tick(chat, reply));
      } on CoreError catch (e) {
        reply.error = e.message;
      }
    }
    _changed(chat);
  }

  void _tick(ChatSession chat, ChatMessage reply) {
    final job = chat._job;
    if (job == null) return;
    final before = reply.text.length;
    try {
      final r = core({'op': 'ai.poll', 'job': job}) as Map<String, dynamic>;
      reply.text = r['text'] as String;
      if (r['done'] == true) {
        reply.error = r['error'] as String?;
        chat._finish();
      }
    } on CoreError catch (e) {
      reply.error = e.message;
      chat._finish();
    }
    if (!chat.busy) {
      _changed(chat);
    } else if (reply.text.length != before) {
      chat.revision++;
      notifyListeners();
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
