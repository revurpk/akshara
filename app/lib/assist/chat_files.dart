// Files for the AI chat. "@name" in a message gives the model that file:
// documents and text files as text, pictures and audio as they are for
// models that can use them, and otherwise what can be made of them on this
// computer (a transcript, pictures from a video).
//
// PDF files are read page by page (see ChatFileReader.readPages): the text that
// is stored in the file, or if it is missing or may be wrong (scans, old Indian
// fonts) what a model reads in a picture of that page. "@name.pdf#3-7" gives
// only those pages, and "@name.pdf:image" sends their pictures instead of
// their text. The files are opened by akshara-pdf (crates/pdf), a program of its own with limited memory and
// time, so that a damaged or malicious file cannot end Akshara.
//
// Audio other than WAV (or MP3 for models that can hear) and all video need
// ffmpeg. Akshara does not include it, but uses it if it is installed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' show visibleForTesting;

import '../core/file_dialog.dart';
import '../core/native.dart';
import '../core/paths.dart';
import '../core/programs.dart';
import '../l10n/l10n.dart';
import 'assist_settings.dart';

/// A file that was sent with a message.
class ChatFile {
  ChatFile({required this.name, required this.kind, this.text = '', this.media = const [], this.note}) : hasMedia = media.isNotEmpty;

  /// Reads a saved file; throws if it is not one. Pictures and audio are not
  /// saved, see [request].
  ChatFile.fromJson(Map<String, dynamic> data)
      : name = data['name'] as String,
        kind = ChatFileKind.values.byName(data['kind'] as String),
        text = data['text'] as String,
        note = data['note'] as String?,
        hasMedia = data['media'] == true,
        media = const [];

  /// The name as it was written after the "@".
  final String name;
  final ChatFileKind kind;

  /// The text for the model: the content, or what [media] are.
  final String text;

  /// Pictures and audio as base64.
  final List<String> media;

  /// Whether there were [media] when the file was sent.
  final bool hasMedia;

  /// What the user should know, such as that the sound is missing.
  final String? note;

  /// About how long this is in a request.
  int get size => media.fold(text.length, (sum, m) => sum + m.length);

  /// Whether the pictures or audio were lost because Akshara was closed.
  bool get expired => hasMedia && media.isEmpty;

  Map<String, dynamic> toJson() => {'name': name, 'kind': kind.name, 'text': text, 'note': ?note, if (hasMedia) 'media': true};

  /// What `ai.chat` gets.
  Map<String, dynamic> get request => {
        'name': name,
        'text': expired ? '$text\n(Its pictures or audio are no longer attached.)' : text,
        'media': media,
      };
}

enum ChatFileKind { text, picture, audio, video }

/// Why a file cannot be sent, for the user.
class ChatFileError implements Exception {
  ChatFileError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Thrown by [ChatFileReader.read] after [ChatFileReader.cancel].
class ChatFileCancelled implements Exception {}

const _pictures = {...pictureExtensions, 'heic', 'heif'};
const _audio = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'oga', 'opus', 'flac', 'wma', 'aiff', 'aif', 'amr'};
const _video = {'mp4', 'm4v', 'mov', 'mkv', 'webm', 'avi', 'wmv', 'flv', 'mpg', 'mpeg', '3gp', 'ogv'};

ChatFileKind chatFileKind(String path) {
  final ext = extensionOf(path);
  if (_pictures.contains(ext)) return ChatFileKind.picture;
  if (_audio.contains(ext)) return ChatFileKind.audio;
  if (_video.contains(ext)) return ChatFileKind.video;
  return ChatFileKind.text;
}

// ---- "@name" ----------------------------------------------------------------

/// Not inside a word, so that e-mail addresses are left alone.
final _mention = RegExp(r'(?<=^|[\s(\[{])@(?:"([^"\n]+)"((?:#\d+(?:-\d+)?)?(?::image\b)?)|([^\s"]+))');

/// The pages of a PDF file, from 1.
typedef PdfPages = ({int first, int last});

/// A file named in a message. [images]: send pictures of the pages.
typedef Mention = ({String name, String path, PdfPages? pages, bool images});

final _pages = RegExp(r'^(.+\.pdf)(?:#(\d{1,6})(?:-(\d{1,6}))?)?(:image)?$', caseSensitive: false);

/// Whether [text] may name a PDF file.
bool mayNamePdf(String text) => text.contains(RegExp(r'@.*\.pdf', caseSensitive: false));

/// The "@name" that ends at the cursor, possibly with an open quote.
final _typing = RegExp(r'(?:^|[\s(\[{])@(?:"([^"\n]*)|([^\s"]*))$');

/// Most files in one message.
const _maxFiles = 20;

/// [text] without the "@name"s.
String withoutMentions(String text) => text.replaceAll(_mention, '').trim();

/// How "@name" is written for [name], or null if it cannot be.
String? mentionOf(String name) {
  if (name.contains(RegExp(r'["\x00-\x1f]'))) return null;
  return name.contains(RegExp(r'\s')) ? '@"$name"' : '@$name';
}

/// The folders that relative names start from.
List<String> _folders(String? folder) => [?folder, documentsDirectory(), homeDirectory()];

/// Network paths are refused: on Windows just looking for such a file
/// connects to the server it names and signs in there.
bool _allowed(String name) => !Platform.isWindows || !(name.startsWith(RegExp(r'[\\/]{2}')) || name.contains('?'));

/// The paths that [name] can stand for, the first that exists counts.
List<String> _candidates(String name, String? folder) {
  if (!_allowed(name)) return const [];
  final sep = Platform.pathSeparator;
  if (name == '~' || name.startsWith('~/') || name.startsWith('~\\')) return ['${homeDirectory()}$sep${name.length < 2 ? '' : name.substring(2)}'];
  if (name.startsWith('/') || Platform.isWindows && name.startsWith(RegExp(r'\\|[A-Za-z]:'))) return [name];
  return [for (final f in _folders(folder)) '$f$sep$name'];
}

String? _find(String name, String? folder) {
  for (final path in _candidates(name, folder)) {
    if (!FileSystemEntity.isFileSync(path)) continue;
    final full = File(path).absolute.path;
    // Windows takes both, and the same file must not be attached twice.
    return Platform.isWindows ? full.replaceAll('/', r'\') : full;
  }
  return null;
}

/// The file called [name], or the pages of one ("name.pdf#3-7:image").
Mention? _findMention(String name, String? folder) {
  var path = _find(name, folder);
  if (path != null) return (name: name, path: path, pages: null, images: false);
  final m = _pages.firstMatch(name);
  path = m == null ? null : _find(m[1]!, folder);
  if (path == null) return null;
  final first = m![2];
  return (
    name: name,
    path: path,
    pages: first == null ? null : (first: int.parse(first), last: int.parse(m[3] ?? first)),
    images: m[4] != null,
  );
}

/// The files that [text] names. Relative names are looked up in [folder],
/// the documents folder and the home folder. Throws a [ChatFileError] for a
/// missing file; but "@word" that is not a file and does not look like one
/// is just text.
List<Mention> findMentions(String text, {String? folder}) {
  final found = <(String, PdfPages?, bool), Mention>{};
  for (final m in _mention.allMatches(text)) {
    final quoted = m.group(1);
    final name = quoted == null ? m.group(3)! : '$quoted${m.group(2) ?? ''}';
    var file = _findMention(name, folder);
    if (file == null && quoted == null) {
      // "see @notes.txt, please"
      final end = RegExp(r'''[.,;:!?)\]}'’”।॥]$''');
      var shorter = name;
      while (file == null && end.hasMatch(shorter)) {
        shorter = shorter.substring(0, shorter.length - 1);
        if (shorter.isNotEmpty) file = _findMention(shorter, folder);
      }
    }
    if (file != null) {
      found.putIfAbsent((file.path, file.pages, file.images), () => file!);
    } else if (quoted != null || name.contains(RegExp(r'[/\\]|\.[A-Za-z][A-Za-z0-9]*([^A-Za-z0-9]*|#[\d-]+(:image)?|:image)$'))) {
      throw ChatFileError(t('File not found: {name}', {'name': name}));
    }
  }
  if (found.length > _maxFiles) throw ChatFileError(t('A message can have at most {n} files.', {'n': _maxFiles}));
  return found.values.toList();
}

/// A file or folder that completes the "@name" being written.
class FileSuggestion {
  FileSuggestion(this.name, this.isFolder);

  final String name;
  final bool isFolder;

  String get label => isFolder ? '${baseName(name)}/' : baseName(name);
}

/// The unfinished name before the cursor at the end of [before], or null.
String? typedMention(String before) {
  final m = _typing.firstMatch(before);
  return m == null ? null : m.group(1) ?? m.group(2)!;
}

/// Replaces the unfinished name at the end of [before] with [s]. A folder
/// is left open, to go on with what is in it.
String completeMention(String before, FileSuggestion s) {
  final start = before.length - typedMention(before)!.length;
  final at = before.lastIndexOf('@', start - 1); // before the name (and its quote)
  if (!s.isFolder) return '${before.substring(0, at)}${mentionOf(s.name)} ';
  return '${before.substring(0, at)}@${s.name.contains(RegExp(r'\s')) ? '"' : ''}${s.name}/';
}

/// Most entries of a folder that are looked at.
const _maxEntries = 5000;

/// Files and folders that [typed] can become, the best first. Nothing if it
/// already is a file.
Future<List<FileSuggestion>> suggestFiles(String typed, {String? folder, int limit = 8}) async {
  if (!_allowed(typed) || typed.isNotEmpty && _find(typed, folder) != null) return const [];
  final cut = typed.lastIndexOf(Platform.isWindows ? RegExp(r'[\\/]') : '/') + 1;
  final dir = typed.substring(0, cut), query = typed.substring(cut).toLowerCase();
  final out = <String, FileSuggestion>{};
  for (final path in dir.isEmpty ? _folders(folder) : _candidates(dir, folder)) {
    try {
      await for (final e in Directory(path).list().take(_maxEntries)) {
        final name = baseName(e.path);
        if (e is Link || name.startsWith('.') != query.startsWith('.')) continue;
        if (!name.toLowerCase().contains(query) || mentionOf(name) == null) continue;
        out.putIfAbsent(name, () => FileSuggestion('$dir$name', e is Directory));
      }
    } on FileSystemException {
      // Not a folder, or not allowed to read it.
    }
  }
  int rank(FileSuggestion s) => baseName(s.name).toLowerCase().startsWith(query) ? 0 : 1;
  final list = out.values.toList()
    ..sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return list.take(limit).toList();
}

// ---- reading ----------------------------------------------------------------

/// Overrides [pdfReader].
@visibleForTesting
String? pdfReaderOverride;

/// Where the program that reads PDF files is for an app that is in [dir]. It
/// comes with Akshara on desktops; apps on phones cannot start programs.
@visibleForTesting
String? pdfReaderIn(String dir, String system) => switch (system) {
      'linux' => '$dir/lib/akshara-pdf',
      'windows' => '$dir\\akshara-pdf.exe',
      // Contents/MacOS, see packaging/macos/add-pdf-reader.sh.
      'macos' => '$dir/akshara-pdf',
      _ => null,
    };

/// The full path of the program that reads PDF files. It is never looked for
/// anywhere else.
String? pdfReader() {
  final path = pdfReaderOverride ?? pdfReaderIn(File(Platform.resolvedExecutable).parent.path, Platform.operatingSystem);
  return path != null && File(path).existsSync() ? path : null;
}

/// Larger pictures are scaled down: models do not see more detail, and it
/// would take up the request.
const _maxPictureSide = 1536;
const _maxPictureBytes = 4 << 20;
const _maxPicturePixels = 64 << 20;

/// Largest picture file read, and most audio sent.
const _maxMediaFile = 20 << 20;

/// Most base64 and text of the files of a message. The core allows a little
/// more for the whole chat, but must not be given far more, as that could
/// use up the memory.
const maxChatFiles = 32 << 20;

/// Largest PDF file, as in crates/pdf.
const _maxPdfFile = 512 << 20;

/// How many pages of a PDF file are asked for at once, to start the reader
/// less often.
const _pageBatch = 20;

/// The longer side of the picture of a page that a model reads. It is the
/// only one in its request, so it can be larger than others.
const _ocrSide = 2048;

/// Longest time for a model to read a page.
const _ocrTime = Duration(minutes: 10);

/// After so many errors of Ollama in a row, no more pages are read.
const _maxOcrErrors = 3;

/// Most text that is read of one PDF file.
const _maxPdfText = 8 << 20;

/// Most pages of a PDF file sent as pictures, their longer side, and how
/// much base64 they may be together (a chat can have 32 MiB).
const _maxPagePictures = 20;
const _pageSide = 1536;
const _maxPageData = 28 << 20;

/// Video pictures, and the longest audio or video.
const _frames = 8;
const _maxMinutes = 60;

/// Containers that cannot refer to other files, unlike playlists, which
/// ffmpeg would follow whatever the file is called.
const _formats = 'mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,avi,mpeg,mpegts,flv,ogg,wav,w64,mp3,flac,aac,asf,aiff,caf,amr';

/// How the text of a PDF page was found.
enum PdfPageKind {
  /// It is stored in the file.
  stored,

  /// It is stored in the file, but may be missing or wrong.
  unsure,

  /// [PdfPage.model] read it in a picture of the page.
  ocr,

  /// The same, but it is not complete.
  cutOff,

  /// It could not be read, see [PdfPage.error].
  missing,
}

/// The text of a page of a PDF file.
class PdfPage {
  PdfPage(this.number, this.kind, this.text, {this.model, this.error});

  final int number;
  final PdfPageKind kind;

  /// Empty if there is no text on the page.
  final String text;
  final String? model;

  /// Why the page was not read, or not from a picture.
  final String? error;
}

/// Whether nothing is known about the text of [page].
bool isMissing(PdfPage page) => page.kind == PdfPageKind.missing || page.kind == PdfPageKind.unsure && page.text.isEmpty;

/// What models are told about [page].
String pageTitle(PdfPage page) =>
    'Page ${page.number}${switch (page.kind) {
      PdfPageKind.ocr => ' (read from a picture, may have mistakes)',
      PdfPageKind.cutOff => ' (read from a picture, not complete)',
      PdfPageKind.unsure => ' (the text may be missing or wrong)',
      _ => '',
    }}';

/// The pages of a PDF file that were read.
class PdfText {
  PdfText({required this.count, required this.first, required this.last, required this.pages, this.error, this.stopped = false});

  /// How many pages the file has.
  final int count;

  /// The pages that were asked for.
  final int first, last;

  /// The pages that were read. If they are fewer, [stopped] is true or
  /// [error] says why.
  final List<PdfPage> pages;
  final String? error;
  final bool stopped;
}

/// A PDF file as it was when it was opened.
class _PdfFile {
  const _PdfFile(this.path, this.size, this.modified);

  factory _PdfFile.look(String path) {
    final stat = File(path).statSync();
    return _PdfFile(path, stat.size, stat.modified);
  }

  final String path;
  final int size;
  final DateTime modified;

  @override
  bool operator ==(Object other) => other is _PdfFile && other.path == path && other.size == size && other.modified == modified;

  @override
  int get hashCode => Object.hash(path, size, modified);
}

/// Pages that models have read, so that a later question about them does not
/// take as long again: for each file, the pages by number. Only in memory.
final _ocrPages = <_PdfFile, Map<int, PdfPage>>{};
const _maxOcrFiles = 20;

/// Forgets the pages that models have read.
void forgetOcrPages() => _ocrPages.clear();

/// Reads files for [model], for one message. Scanned pages are read by
/// [ocrModel], by default [model]. It may only be on the internet with
/// [ocrCloud].
class ChatFileReader {
  ChatFileReader({required this.url, required this.model, String? ocrModel, this.ocrCloud = false, this.onPage}) : ocrModel = ocrModel ?? model;

  final String url;

  /// Null if there is none, which is enough for [readPages] without OCR.
  final String? model;
  final String? ocrModel;
  final bool ocrCloud;

  /// Called with each page of a PDF file before it is read, and the last
  /// page.
  final void Function(int page, int last)? onPage;

  bool _cancelled = false;
  Process? _process;
  int? _session;
  int? _job;
  final _infos = <String, Map<String, dynamic>>{};

  /// Makes [read] throw [ChatFileCancelled] soon.
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _process?.kill(ProcessSignal.sigkill);
    final session = _session;
    _session = null;
    if (session != null) core({'op': 'voice.cancel', 'session': session});
    _stopJob();
  }

  void _stopJob() {
    final job = _job;
    _job = null;
    if (job != null) core({'op': 'ai.cancel', 'job': job});
  }

  void _check() {
    if (_cancelled) throw ChatFileCancelled();
  }

  Future<ChatFile> read(String name, String path, {PdfPages? pages, bool images = false}) => _explain(name, () async {
        final file = await switch (chatFileKind(path)) {
          ChatFileKind.picture => _picture(name, path),
          ChatFileKind.audio => _sound(name, path),
          ChatFileKind.video => _film(name, path),
          ChatFileKind.text when extensionOf(path) == 'pdf' => images ? _pdfPictures(name, path, pages) : _pdf(name, path, pages),
          ChatFileKind.text => _text(name, path),
        };
        _check();
        return file;
      });

  /// Makes errors say which file could not be read.
  Future<T> _explain<T>(String name, Future<T> Function() read) async {
    try {
      return await read();
    } catch (e) {
      _check();
      final reason = _reason(e);
      if (reason == null) rethrow;
      throw ChatFileError(t('{name} could not be read: {error}', {'name': name, 'error': reason}));
    }
  }

  /// What an error that can happen while reading says, or null for others.
  static String? _reason(Object e) => switch (e) {
        ChatFileError() || CoreError() => '$e',
        FileSystemException() => e.osError?.message ?? e.message,
        ProcessException() => e.message,
        _ => null,
      };

  /// Whether a model (by default [model]) can do something, or null if
  /// Ollama does not say.
  Future<bool?> _can(String what, [String? of]) async {
    final name = of ?? model;
    if (name == null) return false;
    final info = _infos[name] ??= await coreAsync({'op': 'ai.model_info', 'url': url, 'model': name}) as Map<String, dynamic>;
    _check();
    return info[what] as bool?;
  }

  Future<ChatFile> _text(String name, String path) async {
    final r = await coreAsync({'op': 'file_text', 'path': path}) as Map<String, dynamic>;
    return ChatFile(name: name, kind: ChatFileKind.text, text: r['text'] as String);
  }

  /// Runs the PDF reader (see crates/pdf/src/main.rs) on a file. It gets the
  /// file piece by piece, because large ones would use up Akshara's memory.
  Future<Uint8List> _pdfReader(_PdfFile file, List<Object> args) async {
    final program = pdfReader();
    if (program == null) throw ChatFileError(t('PDF files cannot be read on this device.'));
    // Not more than was checked, if the file grows.
    final input = File(file.path).openRead(0, file.size);
    final r = await _start(program, [for (final a in args) '$a'], input: input, time: const Duration(minutes: 2));
    // All pages must be from the same file.
    if (_PdfFile.look(file.path) != file) throw ChatFileError(t('The file was changed while it was being read. Try again.'));
    if (r.code == 0) return r.output;
    // It ended by itself, or crashed.
    throw ChatFileError(r.code == 2 && r.errors.isNotEmpty ? r.errors : t('The file is damaged, or too complex to be read safely.'));
  }

  /// Opens a PDF file, and checks and completes the [pages] asked for.
  Future<({_PdfFile file, int count, int first, int last})> _openPdf(String name, String path, PdfPages? pages) async {
    final file = _PdfFile.look(path);
    if (file.size > _maxPdfFile) throw _tooLarge(_maxPdfFile);
    final count = int.parse(ascii.decode(await _pdfReader(file, ['count'])));
    final first = pages?.first ?? 1, last = pages?.last ?? count;
    if (first < 1 || last < first || last > count) {
      throw ChatFileError(t('Choose pages from 1 to {n}, for example {example}.', {'n': count, 'example': '${_withoutPages(name)}#1'}));
    }
    return (file: file, count: count, first: first, last: last);
  }

  /// The text of the pages of a PDF file. Pages whose text is missing or may
  /// be wrong are read by [ocrModel], one at a time, so that each has the
  /// whole context and one bad page does not spoil the others. Keeps the
  /// pages that were read if it is cancelled or cannot go on.
  ///
  /// Pages that were read by another model before are only used again with
  /// [anyModel].
  Future<PdfText> readPages(String name, String path, {PdfPages? pages, bool anyModel = false}) => _explain(name, () async {
        final pdf = await _openPdf(name, path, pages);
        final (:file, :count, :first, :last) = pdf;
        final known = _ocrPagesOf(file);
        final out = <PdfPage>[];
        String? error;
        var errors = 0, size = 0;
        try {
          read:
          for (var from = first; from <= last; from += _pageBatch) {
            onPage?.call(from, last);
            final batch = await _storedPages(file, from, min(from + _pageBatch - 1, last));
            for (final (i, stored) in batch.indexed) {
              final number = from + i;
              onPage?.call(number, last);
              var page = stored;
              if (stored.kind != PdfPageKind.stored) {
                final before = known[number];
                if (before != null && (anyModel || before.model == ocrModel)) {
                  page = before;
                } else {
                  try {
                    page = await _ocr(file, number);
                    errors = 0;
                    if (page.kind == PdfPageKind.ocr) known[number] = page;
                  } on _OllamaError catch (e) {
                    page = PdfPage(number, stored.kind, stored.text, error: e.message);
                    if (++errors == _maxOcrErrors) error = e.message;
                  } on ChatFileCancelled {
                    rethrow;
                  } catch (e) {
                    final reason = _reason(e);
                    if (reason == null) rethrow;
                    page = PdfPage(number, stored.kind, stored.text, error: reason);
                  }
                }
              }
              size += page.text.length;
              if (size > _maxPdfText) {
                error = t('The text is too long. Choose fewer pages.');
                break read;
              }
              out.add(page);
              if (error != null) break read;
            }
          }
          _check();
        } on ChatFileCancelled {
          return PdfText(count: count, first: first, last: last, pages: out, stopped: true);
        }
        return PdfText(count: count, first: first, last: last, pages: out, error: error);
      });

  static Map<int, PdfPage> _ocrPagesOf(_PdfFile file) {
    // The file used last comes last.
    final pages = _ocrPages[file] = _ocrPages.remove(file) ?? {};
    if (_ocrPages.length > _maxOcrFiles) _ocrPages.remove(_ocrPages.keys.first);
    return pages;
  }

  /// The text that is stored in the file. If some pages cannot be read
  /// together, each is tried alone, so that only the bad ones are missing.
  Future<List<PdfPage>> _storedPages(_PdfFile file, int first, int last) async {
    try {
      final all = utf8.decode(await _pdfReader(file, ['text', first, last]));
      final pages = [
        // See crates/pdf/src/main.rs.
        for (final (i, page) in all.split('\f').indexed)
          PdfPage(first + i, page.startsWith('+') ? PdfPageKind.stored : PdfPageKind.unsure, page.substring(1)),
      ];
      if (pages.length == last - first + 1) return pages;
      throw ChatFileError(t('The file is damaged, or too complex to be read safely.'));
    } on ChatFileError catch (e) {
      _check();
      if (first == last) return [PdfPage(first, PdfPageKind.missing, '', error: e.message)];
      return [for (var page = first; page <= last; page++) ...await _storedPages(file, page, page)];
    }
  }

  /// What [ocrModel] reads in a picture of a page.
  Future<PdfPage> _ocr(_PdfFile file, int page) async {
    final bool? see;
    try {
      see = await _can('vision', ocrModel);
    } on CoreError catch (e) {
      throw _OllamaError(e.message);
    }
    if (see == false) throw ChatFileError(t('Reading this page needs a model that can see pictures.'));
    final picture = base64Encode(await _pdfReader(file, ['page', page, _ocrSide]));
    _check();
    try {
      final started = core({'op': 'ai.ocr', 'url': url, 'model': ocrModel, 'picture': picture, 'allow_cloud': ocrCloud}) as Map<String, dynamic>;
      _job = started['job'] as int;
      final clock = Stopwatch()..start();
      while (true) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        _check();
        final r = core({'op': 'ai.poll', 'job': _job}) as Map<String, dynamic>;
        final late = clock.elapsed > _ocrTime;
        if (r['done'] != true && !late) continue;
        if (r['done'] == true) _job = null;
        if (r['error'] case final String error) throw _OllamaError(error);
        final whole = !late && r['complete'] == true && r['cut_off'] != true;
        final text = _cleanOcr(r['text'] as String);
        if (text == null) {
          // That a model finds no text does not mean that there is none. But
          // pages can be empty, so this does not stop reading. Without an
          // answer (some models only think) the next pages would fail too.
          if (whole) throw ChatFileError(t('The model found no text. The page may be empty, or the model cannot read it.'));
          throw _OllamaError(late ? t('Reading the file took too long.') : t('The model gave no answer.'));
        }
        return PdfPage(page, whole ? PdfPageKind.ocr : PdfPageKind.cutOff, text, model: ocrModel);
      }
    } on CoreError catch (e) {
      throw _OllamaError(e.message);
    } finally {
      _stopJob();
    }
  }

  /// The text of an answer to the request to read a page, or null if it has
  /// none: no letters or digits (an empty table, for example), or only says
  /// that there is none.
  static String? _cleanOcr(String answer) {
    var text = answer.replaceAll('\r\n', '\n').trim();
    // Some models put everything in a code block.
    final block = RegExp(r'^```[a-z]*\n((?:(?!```)[^])*)```$').firstMatch(text);
    if (block != null) text = block[1]!.trim();
    // Not \W, which also stands for Indian letters.
    final none = RegExp(
      r'^[^\p{L}\p{M}\p{N}]*(there is )?no (visible |readable )?text( found| on this page| in (this|the) image)?[^\p{L}\p{M}\p{N}]*$',
      caseSensitive: false,
      unicode: true,
    );
    return none.hasMatch(text) || !text.contains(RegExp(r'[\p{L}\p{N}]', unicode: true)) ? null : text;
  }

  Future<ChatFile> _pdf(String name, String path, PdfPages? pages) async {
    final pdf = await readPages(name, path, pages: pages, anyModel: true);
    _check();
    // Part of what was asked for could give a wrong answer.
    if (pdf.error case final error?) throw ChatFileError(error);
    int count(PdfPageKind kind) => pdf.pages.where((p) => p.kind == kind && (kind != PdfPageKind.unsure || p.text.isNotEmpty)).length;
    final missing = [
      for (final p in pdf.pages)
        if (isMissing(p)) p.number,
    ];
    if (missing.length == pdf.pages.length) {
      final error = pdf.pages.first.error;
      throw ChatFileError(
        await _can('vision', ocrModel).catchError((_) => null) == false
            ? t('These pages have no text; they may be scanned. Choose a model that can see pictures, for example gemma3.')
            : error ?? t('The file is damaged, or too complex to be read safely.'),
      );
    }
    final ocr = count(PdfPageKind.ocr), cutOff = count(PdfPageKind.cutOff), unsure = count(PdfPageKind.unsure);
    final text = StringBuffer('The text of a PDF file with ${pdf.count} pages. These are pages ${pdf.first} to ${pdf.last}.');
    for (final p in pdf.pages) {
      if (missing.contains(p.number)) continue;
      text.write('\n--- ${pageTitle(p)} ---\n${p.text.isEmpty ? '(no text)' : p.text}');
    }
    if (missing.isNotEmpty) text.write('\nThese pages could not be read and are missing: ${missing.join(', ')}.');
    return ChatFile(
      name: name,
      kind: ChatFileKind.text,
      text: '$text',
      note: [
        t('text of {n} pages', {'n': pdf.pages.length - missing.length}),
        if (ocr > 0) t('{n} read from pictures', {'n': ocr}),
        if (cutOff > 0) t('{n} not complete', {'n': cutOff}),
        if (unsure > 0) t('{n} may be wrong', {'n': unsure}),
        if (missing.isNotEmpty) t('{n} could not be read', {'n': missing.length}),
      ].join(', '),
    );
  }

  /// Pictures of the pages, for what their text does not show.
  Future<ChatFile> _pdfPictures(String name, String path, PdfPages? pages) async {
    if (await _can('vision') == false) throw _blind();
    final (:file, :count, :first, :last) = await _openPdf(name, path, pages);
    ChatFileError tooMany(int n) =>
        ChatFileError(t('Only {n} of these pages can be sent as pictures. Choose fewer pages, for example {example}.', {
          'n': n,
          'example': '${_withoutPages(name)}#$first-${first + max(n, 1) - 1}:image',
        }));
    if (last - first >= _maxPagePictures) throw tooMany(_maxPagePictures);
    final media = <String>[];
    var size = 0;
    for (var page = first; page <= last; page++) {
      onPage?.call(page, last);
      final data = base64Encode(await _pdfReader(file, ['page', page, _pageSide]));
      size += data.length;
      if (size > _maxPageData) throw tooMany(media.length);
      media.add(data);
    }
    return ChatFile(
      name: name,
      kind: ChatFileKind.text,
      text: 'A PDF file with $count pages. The media are pictures of the pages $first to $last, in this order.',
      media: media,
      note: t('pictures of {n} pages', {'n': media.length}),
    );
  }

  ChatFileError _blind() =>
      ChatFileError(t('{model} cannot see pictures. Choose a model that can, for example gemma3.', {'model': model ?? ''}));

  static String _withoutPages(String name) => _pages.firstMatch(name)?[1] ?? name;

  Future<ChatFile> _picture(String name, String path) async {
    if (await _can('vision') == false) {
      throw _blind();
    }
    final String data;
    if (extensionOf(path) == 'svg') {
      data = await coreAsync({'op': 'svg_to_png', 'path': path, 'max_side': _maxPictureSide}) as String;
    } else {
      data = base64Encode(await _shrink(await _readMedia(path)));
    }
    return ChatFile(name: name, kind: ChatFileKind.picture, text: 'A picture.', media: [data]);
  }

  Future<Uint8List> _readMedia(String path) => _readFile(path, _maxMediaFile);

  Future<Uint8List> _readFile(String path, int max) async {
    final file = File(path);
    final out = BytesBuilder(copy: false);
    if (await file.length() <= max) {
      // The file may grow while it is read.
      await for (final bytes in file.openRead(0, max + 1)) {
        _check();
        out.add(bytes);
      }
      if (out.length <= max) return out.takeBytes();
    }
    throw _tooLarge(max);
  }

  static ChatFileError _tooLarge(int max) => ChatFileError(t('The file is too large: it can have at most {n} MB.', {'n': max >> 20}));

  /// [bytes] if every model can use them, or else as a PNG picture.
  static Future<Uint8List> _shrink(Uint8List bytes) async {
    bool starts(List<int> magic) => bytes.length > magic.length && [for (var i = 0; i < magic.length; i++) bytes[i] == magic[i]].every((b) => b);
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      final image = await ui.ImageDescriptor.encoded(buffer); // only reads the header
      try {
        final side = max(image.width, image.height);
        if (image.width * image.height > _maxPicturePixels) throw ChatFileError(t('The file is too large.'));
        final common = starts(const [0x89, 0x50, 0x4e, 0x47]) || starts(const [0xff, 0xd8, 0xff]);
        if (common && side <= _maxPictureSide && bytes.length <= _maxPictureBytes) return bytes;
        final scale = min(1.0, _maxPictureSide / side);
        final codec = await image.instantiateCodec(
          targetWidth: max(1, (image.width * scale).round()),
          targetHeight: max(1, (image.height * scale).round()),
        );
        final frame = (await codec.getNextFrame()).image;
        try {
          return (await frame.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
        } finally {
          frame.dispose();
          codec.dispose();
        }
      } finally {
        image.dispose();
        buffer.dispose();
      }
    } on ChatFileError {
      rethrow;
    } catch (_) {
      throw ChatFileError(t('The picture is damaged or has an unknown format.'));
    }
  }

  Future<ChatFile> _sound(String name, String path) async {
    final ext = extensionOf(path);
    if (ext == 'mp3' && await _can('audio') == true) {
      return ChatFile(name: name, kind: ChatFileKind.audio, text: 'An audio recording.', media: [base64Encode(await _readMedia(path))]);
    }
    if (ext == 'wav' && findProgram('ffmpeg') == null) return _listen(name, path, path);
    final info = await _probe(path);
    if (!info.sound) throw ChatFileError(t('The file has no sound.'));
    return _withSound(path, (wav) => _listen(name, path, wav));
  }

  /// Gives a WAV file to a model that can hear, or else transcribes it.
  Future<ChatFile> _listen(String name, String path, String wav) async {
    if (await _can('audio') == true) {
      return ChatFile(name: name, kind: ChatFileKind.audio, text: 'An audio recording.', media: [base64Encode(await _readMedia(wav))]);
    }
    final text = await _transcribe(wav);
    return ChatFile(name: name, kind: ChatFileKind.audio, text: 'Transcript of an audio recording:\n$text', note: t('transcript'));
  }

  Future<ChatFile> _film(String name, String path) async {
    final info = await _probe(path);
    final see = info.pictures && await _can('vision') != false;
    final hear = info.sound && await _can('audio') == true;
    final write = info.sound && !hear && AssistSettings.instance.voiceModel != null;
    if (!see && !hear && !write) {
      if (info.pictures) {
        throw _blind();
      }
      if (info.sound) throw ChatFileError(_noSpeechModel);
      throw ChatFileError(t('The file is damaged or has an unknown format.'));
    }
    final media = <String>[];
    final text = StringBuffer('A video');
    if (see) {
      final times = info.seconds > 0 ? [for (var i = 0; i < _frames; i++) info.seconds * (i + 0.5) / _frames] : [0.0];
      final shown = <String>[];
      for (final time in times) {
        final r = await _ffmpeg(path, before: ['-ss', time.toStringAsFixed(3)], after: [
          '-map', '0:v:0', '-frames:v', '1', //
          '-vf', 'scale=768:768:force_original_aspect_ratio=decrease',
          '-f', 'image2pipe', '-c:v', 'png', 'pipe:1',
        ]);
        // Nothing comes out where a damaged file or its pictures end early.
        if (r.code != 0 || r.output.isEmpty) continue;
        media.add(base64Encode(r.output));
        shown.add('${time ~/ 60}:${(time.floor() % 60).toString().padLeft(2, '0')}');
      }
      if (media.isEmpty) throw ChatFileError(t('The file is damaged or has an unknown format.'));
      text.write(', as still pictures at these times (minutes:seconds): ${shown.join(', ')}');
    }
    if (hear || write) {
      await _withSound(path, (wav) async {
        if (hear) {
          media.add(base64Encode(await _readMedia(wav)));
          text.write('. Its sound is the last of the media');
        } else {
          text.write('. Transcript of its sound:\n${await _transcribe(wav)}');
        }
      });
    }
    return ChatFile(
      name: name,
      kind: ChatFileKind.video,
      text: '$text',
      media: media,
      note: [
        if (see) t('{n} pictures', {'n': media.length - (hear ? 1 : 0)}) else if (info.pictures) t('without pictures'),
        if (write) t('transcript') else if (info.sound && !hear) t('without sound'),
      ].join(', '),
    );
  }

  /// Runs ffmpeg on the file at [path]. It may only read that file.
  Future<_Result> _ffmpeg(String path, {List<String> before = const [], List<String> after = const [], String log = 'error'}) =>
      _run('ffmpeg', [
        '-nostdin', '-hide_banner', '-y', '-v', log, //
        '-protocol_whitelist', 'file', '-format_whitelist', _formats, ...before, '-i', 'file:$path', ...after,
      ]);

  Future<({bool pictures, bool sound, double seconds})> _probe(String path) async {
    // Without an output it only describes the file (and fails).
    final out = (await _ffmpeg(path, log: 'info')).errors;
    final pictures = out.contains(RegExp(r'Stream #.*: Video: '));
    final sound = out.contains(RegExp(r'Stream #.*: Audio: '));
    if (!pictures && !sound) throw ChatFileError(t('The file is damaged or has an unknown format.'));
    final d = RegExp(r'Duration: (\d+):(\d+):(\d+(?:\.\d+)?)').firstMatch(out);
    final seconds = d == null ? 0.0 : int.parse(d[1]!) * 3600 + int.parse(d[2]!) * 60 + double.parse(d[3]!);
    if (seconds > _maxMinutes * 60) throw _tooLong();
    return (pictures: pictures, sound: sound, seconds: seconds);
  }

  static ChatFileError _tooLong() => ChatFileError(t('Audio and video can be at most {n} minutes long.', {'n': _maxMinutes}));

  /// Calls [use] with the sound of the file as a (temporary) WAV file.
  Future<T> _withSound<T>(String path, Future<T> Function(String wav) use) async {
    final dir = await Directory.systemTemp.createTemp('akshara-sound-');
    try {
      final wav = '${dir.path}${Platform.pathSeparator}sound.wav';
      // One second more than allowed, to notice files without a duration
      // that are too long.
      final r = await _ffmpeg(path, after: ['-map', '0:a:0', '-t', '${_maxMinutes * 60 + 1}', '-ac', '1', '-ar', '16000', '-c:a', 'pcm_s16le', wav]);
      if (r.code != 0) throw ChatFileError(r.errors.trim());
      if (await File(wav).length() > _maxMinutes * 60 * 32000 + 16000) throw _tooLong();
      return await use(wav);
    } finally {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // The system deletes its temporary files.
      }
    }
  }

  static String get _noSpeechModel =>
      t('The model cannot hear audio. To send a transcript instead, choose a speech model under Voice input in Voice and AI settings.');

  Future<String> _transcribe(String wav) async {
    final s = AssistSettings.instance;
    final speech = s.voiceModel;
    if (speech == null) throw ChatFileError(_noSpeechModel);
    final started = await coreAsync({'op': 'voice.transcribe_file', 'model': speech, 'path': wav, 'language': s.voiceLanguage});
    final session = (started as Map<String, dynamic>)['session'] as int;
    if (_cancelled) core({'op': 'voice.cancel', 'session': session});
    _check();
    _session = session;
    while (true) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      _check();
      final status = core({'op': 'voice.status', 'session': session}) as Map<String, dynamic>;
      if (status['state'] == 'transcribing') continue;
      _session = null;
      if (status['state'] != 'done') throw ChatFileError('${status['error']}');
      final text = (status['text'] as String).trim();
      if (text.isEmpty) throw ChatFileError(t('No speech was recognised.'));
      return text;
    }
  }

  /// Runs an installed program.
  Future<_Result> _run(String name, List<String> args) {
    final program = findProgram(name);
    if (program == null) throw ChatFileError(t('This kind of file needs {program}, which is not installed on this computer.', {'program': name}));
    return _start(program, args, time: const Duration(minutes: 10));
  }

  /// Runs the program at a full path, for at most [time], and gives it
  /// [input].
  Future<_Result> _start(String program, List<String> args, {Stream<List<int>>? input, required Duration time, int maxOutput = 16 << 20}) async {
    _check();
    final process = _process = await Process.start(program, args);
    if (_cancelled) process.kill(ProcessSignal.sigkill);
    var late = false, long = false;
    Object? unreadable;
    final timer = Timer(time, () {
      late = true;
      process.kill(ProcessSignal.sigkill);
    });
    try {
      final output = BytesBuilder(copy: false), errors = BytesBuilder(copy: false);
      // Writing fails if the program ends before it has read everything.
      unawaited(process.stdin.done.then<void>((_) {}, onError: (_) {}));
      final given = input == null ? Future<void>.value() : process.stdin.addStream(input.handleError((Object e) => unreadable ??= e));
      unawaited(given.then<void>((_) {}, onError: (_) {}).then((_) => process.stdin.close()).then<void>((_) {}, onError: (_) {}));
      await Future.wait([
        process.stdout.forEach((b) {
          if (output.length + b.length <= maxOutput) {
            output.add(b);
          } else if (!long) {
            long = true;
            process.kill(ProcessSignal.sigkill);
          }
        }),
        process.stderr.forEach((b) {
          if (errors.length < 1 << 16) errors.add(b);
        }),
      ]);
      final code = await process.exitCode;
      _check();
      if (long) throw ChatFileError(t('The file is too large.'));
      if (late) throw ChatFileError(t('Reading the file took too long.'));
      if (unreadable case final error?) throw error;
      return (code: code, output: output.takeBytes(), errors: utf8.decode(errors.takeBytes(), allowMalformed: true));
    } finally {
      timer.cancel();
      _process = null;
    }
  }
}

/// Ollama could not be reached or answered with an error, so the next page
/// may fail too.
class _OllamaError implements Exception {
  _OllamaError(this.message);

  final String message;
}

typedef _Result = ({int code, Uint8List output, String errors});

/// The text of the pages of a PDF file, for the user.
String describePages(PdfText pdf) {
  final out = StringBuffer();
  for (final p in pdf.pages) {
    final page = {'n': p.number, 'model': p.model ?? '', 'error': p.error ?? ''};
    final title = isMissing(p)
        ? t('Page {n} could not be read: {error}', page)
        : switch (p.kind) {
            PdfPageKind.ocr => t('Page {n}, read from a picture by {model}: check it for mistakes', page),
            PdfPageKind.cutOff => t('Page {n}, read from a picture by {model}: not complete', page),
            PdfPageKind.unsure => t('Page {n}: the text stored in the file may be missing or wrong', page),
            _ => t('Page {n}', page),
          };
    out.write('--- $title ---\n\n${p.text.isEmpty ? '' : '${p.text}\n\n'}');
  }
  final read = pdf.first + pdf.pages.length - 1;
  if (read < pdf.last) {
    out.write('--- ${t('Pages {first} to {last} were not read.', {'first': read + 1, 'last': pdf.last})}');
    out.write('${pdf.error == null ? '' : ' ${pdf.error}'} ---\n');
  }
  return '$out'.trimRight();
}
