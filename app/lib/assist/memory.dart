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
// Off by default (AssistSettings.aiMemory). The notes are saved in
// <settings>/memory.json, never sent to cloud models, and can be seen,
// changed and deleted in the memory dialog.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

class MemoryStore extends ChangeNotifier {
  MemoryStore._();

  static final MemoryStore instance = MemoryStore._();

  /// How long the chats must be quiet before the memory is updated.
  static Duration idle = const Duration(minutes: 2);

  List<MemoryNote>? _notes;

  /// How many messages of each chat were read.
  final Map<String, int> _read = {};

  Timer? _timer;
  int? _job;
  bool _running = false;
  bool _stopped = false;
  String? _error;
  String? _saveError;
  DateTime? _lastRun;

  List<MemoryNote> get notes => List.unmodifiable(_load());

  /// Whether the memory is being updated now.
  bool get running => _running;

  /// Why the last update failed, or null.
  String? get error => _error;

  /// Why the notes could not be saved, or null.
  String? get saveError => _saveError;

  /// When the memory was last updated.
  DateTime? get lastRun => _lastRun;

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
        final read = data['read'] as Map<String, dynamic>? ?? const {};
        for (final e in read.entries) {
          if (e.value is int) _read[e.key] = e.value as int;
        }
      }
    } catch (_) {
      // A damaged file is replaced at the next change.
      notes.clear();
      _read.clear();
    }
    return _notes = notes.take(maxMemoryNotes).toList();
  }

  void _save() {
    final notes = _load();
    try {
      final f = _file;
      f.parent.createSync(recursive: true);
      final tmp = File('${f.path}.tmp');
      tmp.writeAsStringSync(jsonEncode({'version': 1, 'notes': [for (final n in notes) n.toJson()], 'read': _read}), flush: true);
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

  /// Forgets every note. Messages already read are not read again.
  void clear() {
    stop();
    _load().clear();
    _error = null;
    _changed();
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
      }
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

  /// Called by ChatStore when a chat is deleted: its messages are not read.
  void chatDeleted(String id) {
    _load();
    if (_read.remove(id) != null) _save();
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
    try {
      _load();
      final chats = ChatStore.instance.sessions;
      // Chats that are gone (also those not saved, after a restart).
      _read.removeWhere((id, _) => !chats.any((c) => c.id == id));
      for (final chat in chats.reversed) {
        if (chat.busy) continue;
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
          final r = await _ask(batch.map((m) => m.text).toList());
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
          _save();
          notifyListeners();
        }
        if (_stopped) break;
      }
      _save();
      if (!_stopped) _lastRun = DateTime.now();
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

  static int _difference(List<MemoryNote> before, List<MemoryNote> after) {
    final old = {for (final n in before) n.id: n.text};
    final now = {for (final n in after) n.id: n.text};
    return now.entries.where((e) => old[e.key] != e.value).length + old.keys.where((id) => !now.containsKey(id)).length;
  }

  /// The model's answer about [said]; null if it is too long for the context.
  Future<String?> _ask(List<String> said) async {
    final s = AssistSettings.instance;
    final started = await coreAsync({
      'op': 'ai.memory',
      'url': s.aiUrl,
      'model': s.aiModel,
      'notes': [for (final n in _notes!) n.toJson()],
      'said': said,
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
    _error = null;
    _lastRun = null;
    notifyListeners();
  }
}

class _Failed implements Exception {
  _Failed(this.message);

  /// Null when it was stopped.
  final String? message;
}
