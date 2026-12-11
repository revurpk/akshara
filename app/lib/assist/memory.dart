// The AI chat's long-term memory: short notes about the user that later
// chats get as background, learned "in its sleep".
//
// While the user chats, nothing is learned. When the chats have been quiet
// for [MemoryStore.idle], the new messages the user wrote (never answers or
// attached files, see crates/ai/src/memory.rs) are sent with the notes to
// the chat's model, which says which notes to add, change or forget. Pinned
// notes are only changed by the user. A message is only read once: the store
// remembers how many messages of each chat it has read.
//
// If the user also allows files (AssistSettings.aiMemoryFiles), the files
// attached to their messages are read too, one at a time, with their
// pictures and audio while Akshara still has them. A file may have been
// written by anyone, so what the model suggests from it is not applied: it
// waits in [MemoryStore.suggestions] until the user accepts or rejects it.
//
// Off by default (AssistSettings.aiMemory). The notes are saved in
// <settings>/memory.json, never sent to cloud models, and can be seen,
// changed and deleted in the memory dialog.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../core/native.dart';
import '../core/paths.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';
import 'chat_store.dart';

/// The same limits as the core (office_ai::memory).
const maxMemoryNotes = 40;
const maxMemoryNoteChars = 300;
const _maxSaidChars = 12000;

/// Most parts of one file that are read, and most suggestions kept.
const _maxFileParts = 4;
const maxMemorySuggestions = 40;

/// Longest time one request may take.
const _maxTime = Duration(minutes: 10);

class MemoryNote {
  MemoryNote(this.id, this.text, {this.pinned = false, this.sources = const [], this.updated = 0});

  factory MemoryNote._fromJson(Map<String, dynamic> data) => MemoryNote(
        data['id'] as String,
        data['text'] as String,
        pinned: data['pinned'] == true,
        sources: (data['sources'] as List<dynamic>? ?? const []).cast<String>(),
        updated: data['updated'] as int? ?? 0,
      );

  final String id;
  final String text;
  final bool pinned;

  /// The chats it was learned from (`<chat id>#<message>`); empty if the
  /// user wrote it.
  final List<String> sources;

  /// When it was last changed, in milliseconds since 1970.
  final int updated;

  Map<String, dynamic> toJson() => {'id': id, 'text': text, 'pinned': pinned, 'sources': sources, 'updated': updated};
}

/// A change that the model suggested after reading a file.
class MemorySuggestion {
  MemorySuggestion(this.id, this.operation, {required this.file, required this.source});

  factory MemorySuggestion._fromJson(Map<String, dynamic> data) => MemorySuggestion(
        data['id'] as String,
        (data['operation'] as Map<String, dynamic>),
        file: data['file'] as String,
        source: data['source'] as String,
      );

  final String id;

  /// `{op: add|update|forget, id?, text?}`, as the core checked it.
  final Map<String, dynamic> operation;

  /// The name of the file, and where it was attached (`<chat id>#<message>`).
  final String file;
  final String source;

  String get op => operation['op'] as String;
  String? get noteId => operation['id'] as String?;
  String get text => operation['text'] as String? ?? '';

  Map<String, dynamic> toJson() => {'id': id, 'operation': operation, 'file': file, 'source': source};
}

class MemoryStore extends ChangeNotifier {
  MemoryStore._();

  static final MemoryStore instance = MemoryStore._();

  /// How long the chats must be quiet before the memory is updated.
  static Duration idle = const Duration(minutes: 2);

  List<MemoryNote>? _notes;

  /// How many messages of each chat were read, and of how many the files.
  final Map<String, int> _read = {};
  final Map<String, int> _filesRead = {};

  /// How many messages of each chat were skipped when the memory (or its
  /// learning from files) was turned on: what "Learn from earlier chats"
  /// reads.
  final Map<String, int> _skipped = {};
  final Map<String, int> _filesSkipped = {};

  final List<MemorySuggestion> _suggestions = [];
  int _nextSuggestion = 1;

  /// How many files the running update read.
  int _files = 0;

  Timer? _timer;
  int? _job;
  bool _running = false;
  bool _stopped = false;
  String? _error;
  String? _saveError;
  DateTime? _lastRun;
  ({int messages, int files, int changed})? _lastResult;

  List<MemoryNote> get notes => List.unmodifiable(_load());

  /// What the model suggested after reading files, the oldest first.
  List<MemorySuggestion> get suggestions {
    _load();
    return List.unmodifiable(_suggestions);
  }

  /// Whether the memory is being updated now.
  bool get running => _running;

  /// Why the last update failed, or null.
  String? get error => _error;

  /// Why the notes could not be saved, or null.
  String? get saveError => _saveError;

  /// When the memory was last updated.
  DateTime? get lastRun => _lastRun;

  /// What the last finished update read and how many notes it changed.
  ({int messages, int files, int changed})? get lastResult => _lastResult;

  /// Whether chats from before the memory (or its learning from files) was
  /// turned on have something that was skipped.
  bool get hasEarlier {
    _load();
    final files = AssistSettings.instance.aiMemoryFiles;
    return ChatStore.instance.sessions.any((c) => (_skipped[c.id] ?? 0) > 0 || files && (_filesSkipped[c.id] ?? 0) > 0);
  }

  /// Whether chats use the memory and it is updated: it is on and the chat's
  /// model runs on this computer.
  bool get active {
    final s = AssistSettings.instance;
    return s.aiMemory && s.aiModel != null && !s.aiModelIsCloud;
  }

  /// What a new chat message is sent with.
  List<String> get forChat => active ? [for (final n in _load()) n.text] : const [];

  File get _file => File('${settingsDirectory()}${Platform.pathSeparator}memory.json');

  List<MemoryNote> _load() {
    final loaded = _notes;
    if (loaded != null) return loaded;
    final notes = <MemoryNote>[];
    try {
      final f = _file;
      if (f.existsSync() && f.lengthSync() < 1 << 20) {
        final data = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        for (final n in (data['notes'] as List<dynamic>).cast<Map<String, dynamic>>()) {
          notes.add(MemoryNote._fromJson(n));
        }
        // Files from before "skipped" was saved: what was read may have been
        // skipped.
        for (final (key, into) in [
          ('read', _read),
          ('files_read', _filesRead),
          (data.containsKey('skipped') ? 'skipped' : 'read', _skipped),
          (data.containsKey('files_skipped') ? 'files_skipped' : 'files_read', _filesSkipped),
        ]) {
          final read = data[key] as Map<String, dynamic>? ?? const {};
          for (final e in read.entries) {
            if (e.value is int) into[e.key] = e.value as int;
          }
        }
        for (final x in (data['suggestions'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>()) {
          _suggestions.add(MemorySuggestion._fromJson(x));
        }
        _nextSuggestion = data['next_suggestion'] as int? ?? _suggestions.length + 1;
      }
    } catch (_) {
      // A damaged file is replaced at the next change.
      notes.clear();
      _read.clear();
      _filesRead.clear();
      _skipped.clear();
      _filesSkipped.clear();
      _suggestions.clear();
    }
    return _notes = notes.take(maxMemoryNotes).toList();
  }

  void _save() {
    final notes = _load();
    try {
      final f = _file;
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(
        jsonEncode({
          'version': 1,
          'notes': [for (final n in notes) n.toJson()],
          'read': _read,
          'files_read': _filesRead,
          'skipped': _skipped,
          'files_skipped': _filesSkipped,
          'suggestions': [for (final x in _suggestions) x.toJson()],
          'next_suggestion': _nextSuggestion,
        }),
        flush: true,
      );
      tmp.renameSync(f.path);
      _saveError = null;
    } on FileSystemException catch (e) {
      _saveError = e.osError?.message ?? e.message;
    }
  }

  void _changed() {
    _save();
    notifyListeners();
  }

  static String _clean(String text) {
    final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return line.characters.take(maxMemoryNoteChars).toString();
  }

  /// Adds a note written by the user; false if it is empty, already there,
  /// or there are too many.
  bool add(String text) {
    final notes = _load();
    final line = _clean(text);
    if (line.isEmpty || notes.length >= maxMemoryNotes || notes.any((n) => n.text.toLowerCase() == line.toLowerCase())) return false;
    final next = notes.map((n) => int.tryParse(n.id.substring(1)) ?? 0).fold(0, (a, b) => a > b ? a : b) + 1;
    notes.add(MemoryNote('n$next', line, updated: DateTime.now().millisecondsSinceEpoch));
    _changed();
    return true;
  }

  /// Changes a note's text; an empty text deletes it.
  void edit(String id, String text) {
    final notes = _load();
    final i = notes.indexWhere((n) => n.id == id);
    if (i < 0) return;
    final line = _clean(text);
    if (line.isEmpty) {
      notes.removeAt(i);
    } else {
      final n = notes[i];
      notes[i] = MemoryNote(id, line, pinned: n.pinned, sources: n.sources, updated: DateTime.now().millisecondsSinceEpoch);
    }
    _changed();
  }

  void setPinned(String id, bool pinned) {
    final notes = _load();
    final i = notes.indexWhere((n) => n.id == id);
    if (i < 0) return;
    final n = notes[i];
    notes[i] = MemoryNote(id, n.text, pinned: pinned, sources: n.sources, updated: n.updated);
    _changed();
  }

  void delete(String id) {
    _load().removeWhere((n) => n.id == id);
    _changed();
  }

  /// Forgets every note and suggestion. Messages already read are not read
  /// again.
  void clear() {
    stop();
    _load().clear();
    _suggestions.clear();
    _error = null;
    _changed();
  }

  /// Applies a suggestion; false if it no longer changes anything (its note
  /// was changed, pinned or deleted in the meantime). It is removed either way.
  bool accept(String id) {
    _load();
    final i = _suggestions.indexWhere((x) => x.id == id);
    if (i < 0) return false;
    final x = _suggestions.removeAt(i);
    final applied = core({
      'op': 'ai.memory_apply',
      'notes': [for (final n in _notes!) n.toJson()],
      'answer': jsonEncode([x.operation]),
      'source': x.source,
      'now': DateTime.now().millisecondsSinceEpoch,
    }) as Map<String, dynamic>;
    final next = [for (final n in (applied['notes'] as List<dynamic>).cast<Map<String, dynamic>>()) MemoryNote._fromJson(n)];
    final changed = _difference(_notes!, next) > 0;
    _notes = next;
    _changed();
    return changed;
  }

  void reject(String id) {
    _load();
    _suggestions.removeWhere((x) => x.id == id);
    _changed();
  }

  void acceptAll() {
    for (final x in suggestions) {
      accept(x.id);
    }
  }

  void rejectAll() {
    _load();
    _suggestions.clear();
    _changed();
  }

  /// Marks the files of all chats as read, so only files attached from now
  /// on are read.
  void _skipFiles() {
    for (final chat in ChatStore.instance.sessions) {
      _filesRead[chat.id] = chat.messages.length;
      _filesSkipped[chat.id] = chat.messages.length;
    }
  }

  /// Reads the messages (and, if allowed, the files) that were skipped when
  /// the memory was turned on, then everything newer.
  Future<int> learnEarlier() async {
    if (_running || !active) return 0;
    _load();
    final files = AssistSettings.instance.aiMemoryFiles;
    for (final chat in ChatStore.instance.sessions) {
      if (_skipped.remove(chat.id) != null) _read[chat.id] = 0;
      if (files && _filesSkipped.remove(chat.id) != null) _filesRead[chat.id] = 0;
    }
    _save();
    return update();
  }

  /// Turns learning from attached files on or off. Only files attached from
  /// now on are read.
  void setFilesEnabled(bool on) {
    final s = AssistSettings.instance;
    if (on == s.aiMemoryFiles) return;
    _load();
    if (on) {
      _skipFiles();
      _save();
    }
    s.aiMemoryFiles = on;
    notifyListeners();
  }

  /// Turns the memory on or off. It only learns from messages written from
  /// now on, not from older chats.
  void setEnabled(bool on) {
    final s = AssistSettings.instance;
    if (on == s.aiMemory) return;
    _load();
    if (on) {
      for (final chat in ChatStore.instance.sessions) {
        _read[chat.id] = chat.messages.length;
        _skipped[chat.id] = chat.messages.length;
      }
      _skipFiles();
      _save();
    } else {
      stop();
      _timer?.cancel();
      _timer = null;
    }
    s.aiMemory = on;
    notifyListeners();
  }

  /// Called by ChatStore when a chat changed: the memory is updated once the
  /// chats have been quiet for [idle].
  void chatsChanged() {
    _timer?.cancel();
    _timer = null;
    if (!active) return;
    _timer = Timer(idle, () => unawaited(update()));
  }

  /// Called by ChatStore before a message is sent: the user goes first, so a
  /// running update stops and starts again later.
  void userActive() {
    if (_running) stop();
    chatsChanged();
  }

  /// Called by ChatStore when a chat is deleted: its messages and files are
  /// not read, and what its files led to is no longer suggested.
  void chatDeleted(String id) {
    _load();
    final before = _suggestions.length;
    _suggestions.removeWhere((x) => x.source.startsWith('$id#'));
    final read = _read.remove(id) != null;
    final filesRead = _filesRead.remove(id) != null;
    final skipped = _skipped.remove(id) != null;
    final filesSkipped = _filesSkipped.remove(id) != null;
    final removed = read || filesRead || skipped || filesSkipped || _suggestions.length != before;
    if (removed) _changed();
  }

  /// Stops a running update; what was learned so far is kept.
  void stop() {
    _stopped = true;
    final job = _job;
    _job = null;
    if (job != null) {
      try {
        core({'op': 'ai.cancel', 'job': job});
      } catch (_) {}
    }
  }

  /// The user's own messages of [chat] that were not read yet, from the
  /// message [from] on, with their positions.
  static List<({int at, String text})> _unread(ChatSession chat, int from) => [
        for (var i = from; i < chat.messages.length; i++)
          if (chat.messages[i] case final m when m.role == 'user' && !m.aside && m.text.trim().isNotEmpty) (at: i, text: m.text.trim()),
      ];

  /// Reads the new messages of all chats that are not being answered.
  /// Returns how many notes changed. Errors end up in [error].
  Future<int> update() async {
    _timer?.cancel();
    _timer = null;
    if (_running || !active) return 0;
    _running = true;
    _stopped = false;
    _error = null;
    notifyListeners();
    var changed = 0;
    var messages = 0;
    _files = 0;
    try {
      _load();
      final chats = ChatStore.instance.sessions;
      // Chats that are gone (also those not saved, after a restart).
      _read.removeWhere((id, _) => !chats.any((c) => c.id == id));
      _filesRead.removeWhere((id, _) => !chats.any((c) => c.id == id));
      _skipped.removeWhere((id, _) => !chats.any((c) => c.id == id));
      _filesSkipped.removeWhere((id, _) => !chats.any((c) => c.id == id));
      for (final chat in chats.reversed) {
        if (chat.busy) continue;
        if (AssistSettings.instance.aiMemoryFiles) {
          await _readFiles(chat);
        } else {
          _filesRead[chat.id] = chat.messages.length;
        }
        if (_stopped) break;
        var budget = _maxSaidChars;
        while (!_stopped) {
          final from = (_read[chat.id] ?? 0).clamp(0, chat.messages.length);
          final unread = _unread(chat, from);
          if (unread.isEmpty) {
            _read[chat.id] = chat.messages.length;
            break;
          }
          // As many messages as fit, at least one (shortened if needed).
          final batch = <({int at, String text})>[];
          var size = 0;
          for (final m in unread) {
            final text = m.text.characters.take(budget).toString();
            if (batch.isNotEmpty && size + text.length > budget) break;
            batch.add((at: m.at, text: text));
            size += text.length;
          }
          final r = await _ask({'said': batch.map((m) => m.text).toList()});
          if (r == null) {
            // Too long for the context: fewer messages, or skip a long one.
            if (budget > 500) {
              budget ~/= 2;
              continue;
            }
            _read[chat.id] = batch.first.at + 1;
            continue;
          }
          final applied = core({
            'op': 'ai.memory_apply',
            'notes': [for (final n in _notes!) n.toJson()],
            'answer': r,
            'source': '${chat.id}#${batch.last.at}',
            'now': DateTime.now().millisecondsSinceEpoch,
          }) as Map<String, dynamic>;
          final next = [for (final n in (applied['notes'] as List<dynamic>).cast<Map<String, dynamic>>()) MemoryNote._fromJson(n)];
          changed += _difference(_notes!, next);
          _notes = next;
          _read[chat.id] = batch.last.at + 1;
          messages += batch.length;
          _save();
          notifyListeners();
        }
        if (_stopped) break;
      }
      _save();
      if (!_stopped) {
        _lastRun = DateTime.now();
        _lastResult = (messages: messages, files: _files, changed: changed);
      }
    } on CoreError catch (e) {
      _error = e.message;
    } on _Failed catch (e) {
      _error = e.message;
    } finally {
      _running = false;
      _job = null;
      notifyListeners();
    }
    return changed;
  }

  /// Reads the files attached to the user's messages of [chat] that were not
  /// read yet, and keeps what the model suggests.
  Future<void> _readFiles(ChatSession chat) async {
    for (var i = (_filesRead[chat.id] ?? 0).clamp(0, chat.messages.length); i < chat.messages.length && !_stopped; i++) {
      final m = chat.messages[i];
      if (m.role == 'user' && !m.aside) {
        for (final f in m.files) {
          await _readFile(f.name, f.text, f.media, '${chat.id}#$i');
          if (_stopped) return;
        }
      }
      _filesRead[chat.id] = i + 1;
      _save();
    }
  }

  Future<void> _readFile(String name, String text, List<String> media, String source) async {
    var budget = _maxSaidChars;
    var withMedia = media.isNotEmpty;
    final length = text.characters.length;
    // Long files: only the first parts.
    for (var start = 0, part = 1; start < max(length, 1) && part <= _maxFileParts;) {
      final piece = text.characters.skip(start).take(budget).toString();
      final parts = min(_maxFileParts, part - 1 + max(1, ((length - start) / budget).ceil()));
      final String? r;
      try {
        r = await _ask({
          'file': {'name': name, 'text': piece, 'media': withMedia && part == 1 ? media : const <String>[], 'part': part, 'parts': parts},
        });
      } on _Failed catch (e) {
        // The model may not see pictures or hear audio: once more without.
        if (e.message == null || !withMedia || part != 1) rethrow;
        withMedia = false;
        continue;
      }
      if (r == null) {
        if (budget <= 500) return; // the file does not fit
        budget ~/= 2;
        continue;
      }
      final proposed = core({
        'op': 'ai.memory_proposals',
        'notes': [for (final n in _notes!) n.toJson()],
        'answer': r,
      }) as Map<String, dynamic>;
      for (final op in (proposed['operations'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        if (_suggestions.any((x) => jsonEncode(x.operation) == jsonEncode(op))) continue;
        _suggestions.add(MemorySuggestion('s${_nextSuggestion++}', op, file: name, source: source));
        if (_suggestions.length > maxMemorySuggestions) _suggestions.removeAt(0);
      }
      notifyListeners();
      if (part == 1) _files++;
      start += max(piece.characters.length, 1); // also a file of pictures alone
      part++;
    }
  }

  static int _difference(List<MemoryNote> before, List<MemoryNote> after) {
    final old = {for (final n in before) n.id: n.text};
    final now = {for (final n in after) n.id: n.text};
    return now.entries.where((e) => old[e.key] != e.value).length + old.keys.where((id) => !now.containsKey(id)).length;
  }

  /// The model's answer about [what] (`said` or `file`, see `ai.memory`);
  /// null if it is too long for the context.
  Future<String?> _ask(Map<String, Object?> what) async {
    final s = AssistSettings.instance;
    final started = await coreAsync({
      'op': 'ai.memory',
      'url': s.aiUrl,
      'model': s.aiModel,
      'notes': [for (final n in _notes!) n.toJson()],
      ...what,
      'allow_cloud': false,
      'options': {...s.aiOptions, 'temperature': 0, 'think': 'off'},
    }) as Map<String, dynamic>;
    final job = _job = started['job'] as int;
    final clock = Stopwatch()..start();
    while (true) {
      if (_stopped || _job != job) throw _Failed(null);
      final r = core({'op': 'ai.poll', 'job': job}) as Map<String, dynamic>;
      if (r['done'] == true) {
        _job = null;
        if (r['too_long'] == true) return null;
        if (r['error'] case final String error) throw _Failed(error);
        if (r['complete'] != true || r['cut_off'] == true) throw _Failed(t('The model gave no answer.'));
        return r['text'] as String;
      }
      if (clock.elapsed > _maxTime) {
        stop();
        throw _Failed(t('The model took too long.'));
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  /// Forgets what is in memory and reads the file again.
  @visibleForTesting
  void reload() {
    stop();
    _timer?.cancel();
    _timer = null;
    _notes = null;
    _read.clear();
    _filesRead.clear();
    _skipped.clear();
    _filesSkipped.clear();
    _suggestions.clear();
    _nextSuggestion = 1;
    _error = null;
    _lastRun = null;
    _lastResult = null;
    notifyListeners();
  }
}

class _Failed implements Exception {
  _Failed(this.message);

  /// Null when it was stopped.
  final String? message;
}
