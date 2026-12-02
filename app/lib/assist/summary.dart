// Summaries of PDF files of any length. Text that does not fit into the
// context is summarised in parts, and the summaries of the parts are then
// combined, in several steps if needed.
//
// By default Ollama leaves out what does not fit without saying so, and models
// make up the rest. So the size of text is only guessed to divide it, and
// "ai.summary" makes Ollama refuse text that is too long, which is then
// divided further. Every page that could be read is in exactly one part, and
// if a part fails there is no summary of the whole file.

import 'dart:async';
import 'dart:math';

import '../core/native.dart';
import '../l10n/l10n.dart';
import 'chat_files.dart';

/// The context size if neither the user nor the model sets one, and the
/// smallest one that is enough.
const _defaultContext = 16384;
const _minContext = 4096;

/// Most tokens of text in a request, however large the context is: models
/// overlook more in long texts.
const _maxInput = 24000;

/// Tokens for the instructions, with some to spare.
const _overhead = 800;

/// Longest time for one request.
const _maxTime = Duration(minutes: 30);

/// How often a summary that is too long for its limit is asked for again,
/// with fewer words.
const _shorter = 2;

/// Text that is too long and shorter than this is not divided.
const _minPiece = 400;

/// Guesses how many tokens [text] has, rather too many.
int guessTokens(String text) {
  var third = 0; // of a token
  for (final c in text.runes) {
    // Most models have a token for several English letters, for each
    // digit or sign, and for about each Indian letter.
    final letter = c == 0x20 || c >= 0x41 && c <= 0x5a || c >= 0x61 && c <= 0x7a;
    third += letter ? 1 : 3;
  }
  return third ~/ 3 + 1;
}

/// Text about the pages [first] to [last], under a line that says so.
class _Piece {
  _Piece(this.first, this.last, this.title, this.text);

  final int first, last;
  final String title, text;

  late final String content = '--- $title ---\n$text\n';
  late final int tokens = guessTokens(content);

  /// Two halves, if possible divided between lines or words; null if the
  /// text is too short.
  (_Piece, _Piece)? divide() {
    if (text.length < _minPiece) return null;
    final middle = text.length ~/ 2;
    var at = -1;
    for (final end in ['\n', ' ']) {
      at = text.lastIndexOf(end, middle);
      if (at >= text.length ~/ 4) break;
      at = -1;
    }
    if (at < 0) {
      // Not inside a character.
      at = middle;
      if (text.codeUnitAt(at) & 0xfc00 == 0xdc00) at--;
    }
    // The second half keeps the page number, which the model needs.
    return (_Piece(first, last, title, text.substring(0, at)), _Piece(first, last, title, text.substring(at)));
  }
}

/// A summary of some pages.
typedef PartSummary = ({int first, int last, String text});

/// What came of summarising a file.
class Summary {
  Summary({this.text, this.cutOff = false, this.requests = 0, this.parts = const [], this.error});

  /// The summary of the whole file, or null if it was not finished.
  final String? text;

  /// Whether [text] ends too early.
  final bool cutOff;

  /// How many parts the file was divided into.
  final int requests;

  /// If there is no [text], the parts that were finished.
  final List<PartSummary> parts;

  /// Why there is no [text]; null if it was stopped.
  final String? error;
}

/// Summaries of parts, so that the work can go on after it was stopped or
/// failed. Only in memory. The key is everything that was sent.
final _done = <String, String>{};
const _maxDone = 300;

/// Forgets the text of PDF files that models have read or summarised.
void forgetPdfWork() {
  forgetOcrPages();
  _done.clear();
}

class _Stopped implements Exception {}

/// Summarises for one request of the user. [options] are those of the chat.
class Summarizer {
  Summarizer({required this.url, required this.model, required this.options, required this.allowCloud, required this.request, this.onPart});

  final String url;
  final String model;
  final Map<String, Object> options;
  final bool allowCloud;

  /// What the user wrote, or nothing.
  final String request;

  /// Called before each request: the part and how many there are so far, or
  /// null while summaries are combined.
  final void Function(int part, int parts)? onPart;
  void Function()? onCombine;

  late int _context, _output, _input;
  bool _cancelled = false;
  int? _job;

  /// Makes [summarize] return soon.
  void cancel() {
    _cancelled = true;
    _stopJob();
  }

  void _stopJob() {
    final job = _job;
    _job = null;
    if (job != null) core({'op': 'ai.cancel', 'job': job});
  }

  void _check() {
    if (_cancelled) throw _Stopped();
  }

  Future<Summary> summarize(PdfText pdf) async {
    final parts = <PartSummary>[];
    String? error;
    try {
      await _prepare();
      final pages = [
        for (final p in pdf.pages)
          if (p.text.isNotEmpty) _Piece(p.number, p.number, pageTitle(p), p.text),
      ];
      if (pages.isEmpty) throw ChatFileError(t('These pages have no text; they may be scanned. Choose a model that can see pictures, for example gemma3.'));
      final todo = _group(pages);
      if (todo.length == 1) {
        onPart?.call(1, 1);
        final answer = await _ask('document', todo.single);
        if (answer != null) return Summary(text: answer.text, cutOff: answer.cutOff, requests: 1);
        todo.replaceRange(0, 1, _divide(todo.single));
      }
      while (todo.isNotEmpty) {
        onPart?.call(parts.length + 1, parts.length + todo.length);
        final answer = await _ask('part', todo.first);
        if (answer == null) {
          todo.replaceRange(0, 1, _divide(todo.first));
        } else {
          parts.add((first: todo.first.first.first, last: todo.first.last.last, text: answer.text));
          todo.removeAt(0);
        }
      }
      onCombine?.call();
      final all = await _combine([for (final p in parts) _Piece(p.first, p.last, _partTitle(p), p.text)]);
      return Summary(text: all.text, cutOff: all.cutOff, requests: parts.length);
    } on _Stopped {
      // No error.
    } on ChatFileError catch (e) {
      error = e.message;
    } on CoreError catch (e) {
      error = e.message;
    }
    return Summary(parts: parts, error: error);
  }

  static String _partTitle(PartSummary p) => 'Summary of the pages ${p.first} to ${p.last}';

  /// Decides how much goes into a request. The context size is always set,
  /// because otherwise Ollama chooses it.
  Future<void> _prepare() async {
    final info = await coreAsync({'op': 'ai.model_info', 'url': url, 'model': model}) as Map<String, dynamic>;
    _check();
    final most = info['context_length'] as int?;
    _context = options['num_ctx'] as int? ?? info['num_ctx'] as int? ?? _defaultContext;
    if (most != null) _context = min(_context, most);
    if (_context < _minContext) {
      throw ChatFileError(t('Summaries need a context size of at least {n} tokens. Change it in the model parameters.', {'n': _minContext}));
    }
    _output = (_context ~/ 4).clamp(1024, 4096);
    _input = min(_context - _output - _overhead - guessTokens(request), _maxInput);
    // Two summaries must fit, or they could not be combined.
    if (_input < 2 * _output) throw ChatFileError(t('Your message is too long. Shorten it, or set a larger context size in the model parameters.'));
  }

  /// Divides pieces that are too long, and puts neighbours together as long
  /// as they fit into a request.
  List<List<_Piece>> _group(List<_Piece> pieces, {bool divide = true}) {
    final groups = <List<_Piece>>[];
    var size = 0;
    final todo = pieces.reversed.toList();
    while (todo.isNotEmpty) {
      final piece = todo.removeLast();
      if (divide && piece.tokens > _input) {
        if (piece.divide() case (final a, final b)) {
          todo
            ..add(b)
            ..add(a);
          continue;
        }
      }
      if (groups.isEmpty || size + piece.tokens > _input) {
        groups.add([]);
        size = 0;
      }
      groups.last.add(piece);
      size += piece.tokens;
    }
    return groups;
  }

  /// Two halves of what Ollama refused as too long.
  List<List<_Piece>> _divide(List<_Piece> group) {
    if (group.length > 1) {
      final middle = group.length ~/ 2;
      return [group.sublist(0, middle), group.sublist(middle)];
    }
    if (group.single.divide() case (final a, final b)) return [[a], [b]];
    throw ChatFileError(t('The text does not fit into the context. Set a larger context size in the model parameters.'));
  }

  Future<({String text, bool cutOff})> _combine(List<_Piece> summaries) async {
    var items = summaries;
    if (items.length == 1) return (text: items.single.text, cutOff: false);
    while (true) {
      var todo = _group(items, divide: false);
      if (todo.length == items.length) {
        // The guess may be too high, so let Ollama decide about pairs.
        todo = [for (var i = 0; i < items.length; i += 2) items.sublist(i, min(i + 2, items.length))];
      }
      if (todo.length == 1) {
        final answer = await _ask('all_parts', todo.single);
        if (answer != null) return answer;
        todo = _divide(todo.single);
      }
      final next = <_Piece>[];
      while (todo.isNotEmpty) {
        final group = todo.first;
        final answer = group.length == 1 ? (text: group.single.text, cutOff: false) : await _ask('some_parts', group);
        if (answer == null) {
          todo.replaceRange(0, 1, _divide(group));
        } else {
          final (first, last) = (group.first.first, group.last.last);
          next.add(_Piece(first, last, _partTitle((first: first, last: last, text: '')), answer.text));
          todo.removeAt(0);
        }
      }
      // Otherwise this would never end.
      if (next.length >= items.length) {
        throw ChatFileError(t('The text does not fit into the context. Set a larger context size in the model parameters.'));
      }
      items = next;
    }
  }

  /// Asks for a summary of [group]; null if it is too long. Only the summary
  /// of the whole file can be cut off.
  Future<({String text, bool cutOff})?> _ask(String of, List<_Piece> group) async {
    // Words of Indian languages can have eight tokens or more.
    var words = _output ~/ 10;
    for (var attempt = 0;; attempt++) {
      _check();
      final send = {
        'op': 'ai.summary',
        'url': url,
        'model': model,
        'of': of,
        'text': group.map((p) => p.content).join('\n'),
        'words': words,
        'request': request,
        'allow_cloud': allowCloud,
        'options': {'temperature': 0.2, ...options, 'num_ctx': _context, 'num_predict': _output, 'think': 'off'},
      };
      final key = '$send';
      final known = _done.remove(key);
      if (known != null) {
        _done[key] = known; // the one used last comes last
        return (text: known, cutOff: false);
      }
      final r = await _run(send);
      if (r['too_long'] == true) return null;
      if (r['error'] case final String error) throw ChatFileError(error);
      final text = _clean(r['text'] as String);
      // Some models only think, and shorter summaries would not help.
      if (text.isEmpty) throw ChatFileError(t('The model gave no answer.'));
      if (r['complete'] != true) throw ChatFileError(t('The connection to Ollama ended too early.'));
      if (r['cut_off'] != true) {
        _done[key] = text;
        if (_done.length > _maxDone) _done.remove(_done.keys.first);
        return (text: text, cutOff: false);
      }
      if (attempt == _shorter) {
        if (of == 'document' || of == 'all_parts') return (text: text, cutOff: true);
        throw ChatFileError(
          t('The summary of the pages {first} to {last} was too long. Set a larger context size in the model parameters.', {
            'first': group.first.first,
            'last': group.last.last,
          }),
        );
      }
      words ~/= 2;
    }
  }

  Future<Map<String, dynamic>> _run(Map<String, Object?> send) async {
    final started = await coreAsync(send) as Map<String, dynamic>;
    _job = started['job'] as int;
    try {
      final clock = Stopwatch()..start();
      while (true) {
        _check();
        final r = core({'op': 'ai.poll', 'job': _job}) as Map<String, dynamic>;
        if (r['done'] == true) {
          _job = null;
          return r;
        }
        if (clock.elapsed > _maxTime) throw ChatFileError(t('The model took too long.'));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    } finally {
      _stopJob();
    }
  }

  /// Without the code block that some models put around everything.
  static String _clean(String answer) {
    final text = answer.replaceAll('\r\n', '\n').trim();
    final block = RegExp(r'^```(?:markdown|md)?\n((?:(?!```)[^])*)```$').firstMatch(text);
    return block == null ? text : block[1]!.trim();
  }
}

/// "1–3, 7" for 1, 2, 3 and 7.
String listPages(Iterable<int> pages) {
  final out = <String>[];
  final list = pages.toSet().toList()..sort();
  for (var i = 0; i < list.length;) {
    var end = i;
    while (end + 1 < list.length && list[end + 1] == list[end] + 1) {
      end++;
    }
    out.add(end == i ? '${list[i]}' : '${list[i]}–${list[end]}');
    i = end + 1;
  }
  return out.join(', ');
}

/// The pages that a summary refers to, as in "(p. 12, 15-17)".
Set<int> pagesReferredTo(String summary) {
  final out = <int>{};
  for (final ref in RegExp(r'\(\s*pp?\.\s*([^()]{1,200})\)', caseSensitive: false).allMatches(summary)) {
    for (final m in RegExp(r'(\d{1,6})(?:\s*[-–]\s*(?:pp?\.\s*)?(\d{1,6}))?').allMatches(ref[1]!)) {
      out
        ..add(int.parse(m[1]!))
        ..add(int.parse(m[2] ?? m[1]!));
    }
  }
  return out;
}

/// What the user should know about a summary of [pdf], as Markdown. Akshara
/// writes this, not the model.
String _about(PdfText pdf, Summary summary, String model) {
  List<int> pages(bool Function(PdfPage p) test) => [for (final p in pdf.pages) if (test(p)) p.number];
  final missing = pages(isMissing);
  final unsure = pages((p) => !isMissing(p) && (p.kind == PdfPageKind.unsure || p.kind == PdfPageKind.cutOff));
  final ocr = pages((p) => p.kind == PdfPageKind.ocr);
  final text = {for (final p in pdf.pages) if (p.text.isNotEmpty) p.number};
  final wrong = pagesReferredTo(summary.text!).difference(text);
  return [
    t('Summary by {model} of the pages {first} to {last} (the file has {count}). Models make mistakes: check important points in the file.', {
      'model': model,
      'first': pdf.first,
      'last': pdf.last,
      'count': pdf.count,
    }),
    if (summary.requests > 1) t('The text was summarised in {n} parts, which were then combined. Details can be missing.', {'n': summary.requests}),
    if (missing.isNotEmpty) t('Not in the summary, because they could not be read: pages {pages}.', {'pages': listPages(missing)}),
    if (unsure.isNotEmpty) t('Their text may be missing or wrong: pages {pages}.', {'pages': listPages(unsure)}),
    if (ocr.isNotEmpty) t('Read from pictures by a model, which can make mistakes: pages {pages}.', {'pages': listPages(ocr)}),
    if (wrong.isNotEmpty) t('The summary refers to pages that it was not made from, so these references are wrong: {pages}.', {'pages': listPages(wrong)}),
  ].join('\n\n');
}

/// The finished summary for the user, with what they should know about it.
String describeSummary(PdfText pdf, Summary summary, String model) => '${summary.text}\n\n---\n\n${_about(pdf, summary, model)}';

/// The parts of a summary that was not finished; empty if there are none.
String describeParts(PdfText pdf, Summary summary) {
  if (summary.parts.isEmpty) return '';
  return [
    '${t('This is not a summary of the whole file: it was not finished. These are summaries of some of its parts.')}'
        '${summary.error == null ? '' : ' ${summary.error}'}',
    for (final p in summary.parts) '--- ${t('Pages {first} to {last}', {'first': p.first, 'last': p.last})} ---\n\n${p.text}',
    t('To go on, summarise the file again with the same message and settings.'),
  ].join('\n\n');
}
