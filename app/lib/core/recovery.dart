// Crash recovery: private copies of documents with unsaved changes.
//
// Every running app has its own session id and keeps `<session>.lock` locked
// while it runs. Copies are `<session>-<doc>.<ext>` with a description in
// `<session>-<doc>.<ext>.json`. They are written by the core (`snapshot`,
// which makes them readable only by the user), and deleted as soon as the
// document is saved or closed. Copies whose session is no longer running
// were left by a crash (or the system stopping the app).

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'document.dart';
import 'native.dart';
import 'paths.dart';

/// A document left by a session that did not end normally.
class RecoveredCopy {
  RecoveredCopy._(this.file, this.title, this.source, this.time);

  final File file;
  final String title;

  /// Where the document was saved or imported from, if anywhere.
  final String? source;
  final DateTime time;

  void delete() {
    for (final f in [file, File('${file.path}.json')]) {
      if (f.existsSync()) f.deleteSync();
    }
  }
}

class Recovery {
  Recovery({Directory? directory}) : _dir = directory ?? Directory(_defaultDirectory());

  /// How often changed documents are copied.
  static const interval = Duration(seconds: 30);

  static final _session = RegExp(r'^([0-9a-z]+)-[0-9]+\.(odt|ods|odp|odg|odf)$');

  static String _defaultDirectory() {
    final sep = Platform.pathSeparator;
    // Android leaves `no_backup` out of its cloud backups.
    final base = Platform.isAndroid && settingsDirectoryOverride == null
        ? '${homeDirectory()}${sep}no_backup'
        : settingsDirectory();
    return '$base${sep}recovery';
  }

  final Directory _dir;
  final String _id = '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
      '${Random.secure().nextInt(1 << 32).toRadixString(36)}';
  final List<RandomAccessFile> _locks = [];

  /// The edit count of each document when it was last copied.
  final Map<int, int> _copied = {};
  Future<void>? _running;
  bool _ended = false;

  /// Why the last copy could not be written, or null.
  String? error;

  String _path(String name) => '${_dir.path}${Platform.pathSeparator}$name';

  File _copyOf(OpenDoc doc) => File(_path('$_id-${doc.handle}.${doc.kind.nativeExtension}'));

  /// Locks this session and returns the copies left by others, latest
  /// first. Their sessions stay locked, so that no other window offers them.
  List<RecoveredCopy> start() {
    final out = <RecoveredCopy>[];
    try {
      _dir.createSync(recursive: true);
      _lock(_id);
      final files = [for (final f in _dir.listSync(followLinks: false)) if (f is File) f];
      final ended = <String, bool>{};
      for (final f in files) {
        final name = f.path.split(Platform.pathSeparator).last;
        if (name.startsWith('.akshara-') && name.endsWith('.tmp')) {
          // An interrupted copy; leave recent ones, which may be in progress.
          if (DateTime.now().difference(f.lastModifiedSync()).inHours >= 1) f.deleteSync();
          continue;
        }
        final session = _session.firstMatch(name)?.group(1);
        if (session == null || session == _id) continue;
        if (ended[session] ??= _lock(session)) out.add(_describe(f));
      }
      for (final f in files) {
        final name = f.path.split(Platform.pathSeparator).last;
        final session = name.endsWith('.lock') ? name.substring(0, name.length - 5) : null;
        // Sessions that ended without copies.
        if (session != null && session != _id && !ended.containsKey(session) && _lock(session)) {
          _unlock(_locks.removeLast(), f);
        }
      }
    } on FileSystemException catch (e) {
      error = e.osError?.message ?? e.message;
    }
    out.sort((a, b) => b.time.compareTo(a.time));
    return out;
  }

  /// Whether the session was not running; it is locked then.
  bool _lock(String session) {
    RandomAccessFile? file;
    try {
      file = File(_path('$session.lock')).openSync(mode: FileMode.append);
      file.lockSync(FileLock.exclusive);
      _locks.add(file);
      return true;
    } on FileSystemException {
      file?.closeSync();
      return false;
    }
  }

  void _unlock(RandomAccessFile lock, File file) {
    try {
      lock.closeSync();
      file.deleteSync();
    } on FileSystemException {
      // Found again at the next start.
    }
  }

  RecoveredCopy _describe(File file) {
    var title = file.path.split(Platform.pathSeparator).last;
    String? source;
    try {
      final info = File('${file.path}.json');
      if (info.lengthSync() < 1 << 16) {
        final data = jsonDecode(info.readAsStringSync()) as Map<String, dynamic>;
        title = data['title'] as String;
        source = data['source'] as String?;
      }
    } catch (_) {
      // The document itself is what matters.
    }
    return RecoveredCopy._(file, title, source, file.lastModifiedSync());
  }

  /// Copies the documents that changed since their last copy, and deletes
  /// the copies of those without unsaved changes.
  Future<void> update(List<OpenDoc> docs) async {
    // One at a time, so that an older copy never replaces a newer one.
    while (_running != null) {
      await _running;
    }
    if (_ended) return;
    final run = _update([...docs]);
    _running = run;
    try {
      await run;
    } finally {
      _running = null;
    }
  }

  Future<void> _update(List<OpenDoc> docs) async {
    String? failed;
    for (final doc in docs) {
      if (_ended || doc.closed) continue;
      if (!doc.modified) {
        forget(doc);
        continue;
      }
      final edits = doc.edits;
      if (_copied[doc.handle] == edits) continue;
      try {
        await coreAsync({
          'op': 'snapshot',
          'doc': doc.handle,
          'path': _copyOf(doc).path,
          'info': {'title': doc.title, 'source': doc.path ?? doc.importedFrom},
        });
        _copied[doc.handle] = edits;
      } on CoreError catch (e) {
        if (!doc.closed) failed = e.message;
      }
      // Saved or closed while the copy was written.
      if (_ended || doc.closed || !doc.modified) {
        _copied[doc.handle] = edits;
        forget(doc);
      }
    }
    error = failed;
  }

  /// Whether there is a copy of [doc] from this session.
  bool hasCopy(OpenDoc doc) => _copied.containsKey(doc.handle);

  /// Deletes the copy of a document that was saved or closed.
  void forget(OpenDoc doc) {
    if (_copied.remove(doc.handle) == null) return;
    _delete(doc);
  }

  void _delete(OpenDoc doc) {
    final file = _copyOf(doc);
    for (final f in [file, File('${file.path}.json')]) {
      try {
        if (f.existsSync()) f.deleteSync();
      } on FileSystemException catch (e) {
        error = e.osError?.message ?? e.message;
      }
    }
  }

  /// Ends the session normally: deletes its copies, after one that is still
  /// being written.
  Future<void> end(Iterable<OpenDoc> docs) async {
    if (_ended) return;
    _ended = true;
    await _running;
    docs.forEach(_delete);
    release();
  }

  /// Stops without deleting any copies.
  void release() {
    _ended = true;
    for (final lock in _locks) {
      // Sessions are recognised by their copies; the lock file is created
      // again when needed.
      _unlock(lock, File(lock.path));
    }
    _locks.clear();
  }
}
