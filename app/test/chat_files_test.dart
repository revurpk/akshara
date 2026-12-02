// Tests of files, model parameters, the use of the context and cloud models
// in the AI chat, with a fake Ollama server and a fake ffmpeg.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:akshara/assist/assist_settings.dart';
import 'package:akshara/assist/chat_files.dart';
import 'package:akshara/assist/chat_panel.dart';
import 'package:akshara/assist/chat_store.dart';
import 'package:akshara/assist/model_parameters.dart';
import 'package:akshara/assist/summary.dart';
import 'package:akshara/assist/voice_button.dart';
import 'package:akshara/core/native.dart';
import 'package:akshara/core/paths.dart';
import 'package:akshara/core/programs.dart';
import 'package:akshara/l10n/l10n.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// A PDF file; pages without text only have a black square.
String pdf(List<String> pages) {
  final kids = [for (var i = 0; i < pages.length; i++) '${10 + 2 * i} 0 R'].join(' ');
  final out = StringBuffer('%PDF-1.4\n1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj\n'
      '2 0 obj <</Type/Pages/Kids[$kids]/Count ${pages.length}/MediaBox[0 0 200 100]/Resources<</Font<</F1 3 0 R>>>>>> endobj\n'
      '3 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica>> endobj\n');
  for (final (i, text) in pages.indexed) {
    final content = text.isEmpty ? '0 0 50 50 re f' : 'BT /F1 12 Tf 20 50 Td ($text) Tj ET';
    out.write('${10 + 2 * i} 0 obj <</Type/Page/Parent 2 0 R/Contents ${11 + 2 * i} 0 R>> endobj\n'
        '${11 + 2 * i} 0 obj <</Length ${content.length}>> stream\n$content\nendstream endobj\n');
  }
  out.write('trailer <</Root 1 0 R>>\n');
  return '$out';
}

/// An Ollama that knows one model and remembers what it was asked.
class FakeOllama {
  late final HttpServer server;
  List<String> capabilities = ['completion', 'vision', 'audio', 'thinking'];
  List<Map<String, Object>> models = [];
  int tokens = 1024;
  final chats = <Map<String, dynamic>>[];

  /// Requests to read a page, and the answer to each (from 1), or null for
  /// an error.
  final pages = <Map<String, dynamic>>[];
  Map<String, Object>? Function(int n) onPage = read;
  static Map<String, Object> read(int n) => answer('read $n');
  static Map<String, Object> answer(String text, {bool done = true, String reason = 'stop'}) =>
      {'message': {'content': text}, 'done': done, 'done_reason': reason};

  /// Requests for summaries that fit, and the answer to each (from 1).
  final summaries = <Map<String, dynamic>>[];
  int refused = 0;
  Map<String, Object>? Function(int n, String text) onSummary = (n, _) => answer('Summary $n.');
  String version = '0.40.13';
  Map<String, Object> details = {};

  /// How many characters a token has. With fewer than Akshara guesses,
  /// requests that it thinks fit are refused.
  double charsPerToken = 4;

  static String textOf(Map<String, dynamic> request) =>
      ((request['messages'] as List<dynamic>).last as Map<String, dynamic>)['content'] as String;

  /// The pages that were sent, in order.
  List<int> get pagesSummarised => [
        for (final request in summaries)
          for (final m in RegExp(r'^--- Page (\d+)', multiLine: true).allMatches(textOf(request))) int.parse(m[1]!),
      ];

  String get url => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      Object reply;
      switch (req.uri.path) {
        case '/api/show':
          reply = {
            'capabilities': capabilities,
            'model_info': {'general.architecture': 'x', 'x.context_length': 8192},
            ...details,
          };
        case '/api/ps':
          reply = {
            'models': [
              {'name': 'test-model', 'context_length': 4096},
            ],
          };
        case '/api/tags':
          reply = {'models': models};
        case '/api/version':
          reply = {'version': version};
        case '/api/chat' when body.contains('You summarise documents'):
          final request = jsonDecode(body) as Map<String, dynamic>;
          final size = (request['options'] as Map<String, dynamic>)['num_ctx'] as int;
          final length = (request['messages'] as List<dynamic>).fold(0, (n, m) => n + ((m as Map<String, dynamic>)['content'] as String).length);
          final tokens = length ~/ charsPerToken;
          if (tokens > size) {
            // As Ollama 0.40.13 says it.
            refused++;
            req.response.statusCode = 400;
            reply = {'error': 'request ($tokens tokens) exceeds the available context size ($size tokens), try increasing it'};
          } else {
            summaries.add(request);
            final answer = onSummary(summaries.length, textOf(request));
            if (answer == null) req.response.statusCode = 500;
            reply = answer ?? {'error': 'out of memory'};
          }
        case '/api/chat' when body.contains('Too long for this model'):
          req.response.statusCode = body.contains('"truncate":false') ? 400 : 200;
          reply = body.contains('"truncate":false')
              ? {'error': 'request (11717 tokens) exceeds the available context size (4096 tokens), try increasing it'}
              : answer('made up');
        case '/api/chat' when body.contains('Copy all the text'):
          pages.add(jsonDecode(body) as Map<String, dynamic>);
          final answer = onPage(pages.length);
          if (answer == null) req.response.statusCode = 500;
          reply = answer ?? {'error': 'out of memory'};
        default:
          chats.add(jsonDecode(body) as Map<String, dynamic>);
          req.response.write('${jsonEncode({'message': {'thinking': 'Let me see'}})}\n');
          reply = {
            'message': {'content': 'An answer'},
            'done': true,
            'done_reason': 'length',
            'prompt_eval_count': tokens - 24,
            'eval_count': 24,
          };
      }
      req.response.write(jsonEncode(reply));
      await req.response.close();
    });
  }
}

void main() {
  final skip = useBuiltCore() == null ? 'native library not built' : null;
  final unix = !(Platform.isLinux || Platform.isMacOS);
  final settings = AssistSettings.instance;
  final store = ChatStore.instance;
  late Directory dir;
  late FakeOllama ollama;

  File file(String name, Object content) {
    final f = File('${dir.path}/$name')..parent.createSync(recursive: true);
    content is String ? f.writeAsStringSync(content) : f.writeAsBytesSync(content as List<int>);
    return f;
  }

  /// A program in the folder of helpers.
  void script(String name, String text) {
    final f = file('bin/$name', '#!/bin/sh\n$text\n');
    Process.runSync('chmod', ['700', f.path]);
  }

  setUpAll(() {
    settingsDirectoryOverride = Directory.systemTemp.createTempSync('akshara-test-').path;
    settings.load(Settings.load());
  });

  Future<void> begin() async {
    dir = Directory.systemTemp.createTempSync('akshara-files-');
    Directory('${dir.path}/bin').createSync();
    programDirectoryOverride = '${dir.path}/bin';
    useBuiltPdfReader();
    ollama = FakeOllama();
    await ollama.start();
    settings
      ..aiEnabled = true
      ..aiUrl = ollama.url
      ..aiOptions = {}
      ..voiceModel = null
      ..setOcrModel(null, cloud: false)
      ..setModel('test-model', cloud: false);
    store.deleteAll();
  }

  setUp(() {
    setLanguage(AppLanguage.en);
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.physicalSize = const Size(1200, 1600);
    view.devicePixelRatio = 1.0;
  });

  Future<void> end() async {
    await ollama.server.close(force: true);
    store.deleteAll();
    dir.deleteSync(recursive: true);
  }

  Future<ChatFile> read(String path) => ChatFileReader(url: ollama.url, model: 'test-model').read(path, '${dir.path}/$path');

  Matcher fails(String text) => throwsA(isA<ChatFileError>().having((e) => e.message, 'message', contains(text)));

  group('reading', () {
    setUp(begin);
    tearDown(end);

    test('names are found in text', () {
      file('a.txt', 'a');
      file('my notes.md', 'b');
      file('పత్రం.txt', 'c');
      List<String> names(String text) => [for (final m in findMentions(text, folder: dir.path)) m.name];
      expect(names('Compare @a.txt, (@పత్రం.txt) and @"my notes.md".'), ['a.txt', 'పత్రం.txt', 'my notes.md']);
      expect(names('@a.txt @${dir.path}/a.txt'), ['a.txt'], reason: 'the same file once');
      expect(names('write to me@a.txt or @someone, at @ 5'), isEmpty);
      expect(() => names('see @missing.txt!'), fails('File not found: missing.txt'));
      expect(() => names('see @"missing"'), fails('missing'));
      expect(() => names('see @bin/'), fails('bin/'));
    });

    test('names are suggested and completed', () async {
      file('report.odt', '');
      file('old report.odt', '');
      file('reports/x y.txt', '');
      Future<List<String>> labels(String typed) async => [for (final s in await suggestFiles(typed, folder: dir.path)) s.label];
      expect(await labels('${dir.path}/rep'), ['report.odt', 'reports/', 'old report.odt']);
      expect((await labels('REP')).take(2), ['report.odt', 'reports/']);
      expect(await labels('reports/'), ['x y.txt']);
      expect(await labels('report.odt'), isEmpty, reason: 'it is complete');

      expect(typedMention('see @rep'), 'rep');
      expect(typedMention('see @"my no'), 'my no');
      expect(typedMention('me@rep'), isNull);
      expect(typedMention('@rep '), isNull);
      expect(completeMention('see @rep', FileSuggestion('report.odt', false)), 'see @report.odt ');
      expect(completeMention('@', FileSuggestion('my docs', true)), '@"my docs/');
      expect(completeMention('@"my docs/', FileSuggestion('my docs/@a.txt', false)), '@"my docs/@a.txt" ');
    });

    test('text is read, other files are refused with a reason', () async {
      file('a.csv', 'x,y\n');
      file('data.bin', [0, 1, 2]);
      expect((await read('a.csv')).text, 'x,y\n');
      await expectLater(read('data.bin'), fails('data.bin could not be read'));
      file('paper.pdf', '%PDF-1.7');
      file('song.ogg', 'OggS');
      await expectLater(read('paper.pdf'), fails('not a PDF file, or it is damaged'));
      await expectLater(read('song.ogg'), fails('needs ffmpeg'));
    });

    test('pictures are sent, scaled down if needed', () async {
      Future<Uint8List> png(int w, int h) async {
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder).drawRect(Rect.fromLTWH(0, 0, w / 2, h / 2), ui.Paint());
        final image = await recorder.endRecording().toImage(w, h);
        return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      }

      final small = await png(20, 10);
      file('small.png', small);
      file('big.png', await png(3072, 1000));
      file('drawing.svg', '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>');
      file('broken.jpg', 'no picture');
      expect(base64Decode((await read('small.png')).media.single), small);
      final codec = await ui.instantiateImageCodec(base64Decode((await read('big.png')).media.single));
      final image = (await codec.getNextFrame()).image;
      expect([image.width, image.height], [1536, 500]);
      expect((await read('drawing.svg')).media.single, startsWith('iVBORw0KGgo'));
      await expectLater(read('broken.jpg'), fails('damaged'));
      ollama.capabilities = ['completion'];
      await expectLater(read('small.png'), fails('cannot see pictures'));
    });

    test('audio goes to models that can hear; others need a speech model', () async {
      file('a.wav', 'RIFF....WAVE');
      file('b.mp3', 'ID3');
      expect(utf8.decode(base64Decode((await read('a.wav')).media.single)), 'RIFF....WAVE');
      expect(utf8.decode(base64Decode((await read('b.mp3')).media.single)), 'ID3');
      ollama.capabilities = ['completion'];
      await expectLater(read('a.wav'), fails('choose a speech model'));
      await expectLater(read('b.mp3'), fails('needs ffmpeg'));
    });

    /// Describes the file, or writes "sound" or "frame", and logs its calls.
    void ffmpeg({String duration = '00:01:20.00'}) => script('ffmpeg', '''
echo "\$@" >> "${dir.path}/calls"
for last; do :; done
case "\$last" in
  *.wav) printf sound > "\$last" ;;
  pipe:1) printf frame ;;
  *) echo "  Duration: $duration, start: 0.0" >&2
     echo "  Stream #0:0(und): Video: h264" >&2
     echo "  Stream #0:1[0x2](und): Audio: aac" >&2
     exit 1 ;;
esac''');

    test('a video becomes pictures and sound', () async {
      ffmpeg();
      file('v.mp4', 'video');
      final v = await read('v.mp4');
      expect(v.media, [for (var i = 0; i < 8; i++) base64Encode(utf8.encode('frame')), base64Encode(utf8.encode('sound'))]);
      expect(v.text, contains('0:05, 0:15, 0:25, 0:35, 0:45, 0:55, 1:05, 1:15'));
      expect(v.note, '8 pictures');
      final calls = File('${dir.path}/calls').readAsLinesSync();
      expect(calls, hasLength(10));
      for (final call in calls) {
        expect(call, contains('-protocol_whitelist file -format_whitelist mov,'));
        expect(call, contains('-i file:${dir.path}/v.mp4'));
      }

      ollama.capabilities = ['completion', 'vision'];
      expect((await read('v.mp4')).note, '8 pictures, without sound');
      ollama.capabilities = ['completion'];
      await expectLater(read('v.mp4'), fails('cannot see pictures'));
      ffmpeg(duration: '02:00:00.00');
      await expectLater(read('v.mp4'), fails('at most 60 minutes'));
    }, skip: unix);

    test('reading can be cancelled', () async {
      script('ffmpeg', 'exec sleep 60');
      script('reader', 'exec sleep 60');
      pdfReaderOverride = '${dir.path}/bin/reader';
      file('v.mp4', 'video');
      file('p.pdf', pdf(['one']));
      for (final name in ['v.mp4', 'p.pdf']) {
        final reader = ChatFileReader(url: ollama.url, model: 'test-model');
        final result = reader.read(name, '${dir.path}/$name');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        reader.cancel();
        reader.cancel();
        await expectLater(result, throwsA(isA<ChatFileCancelled>()));
      }
    }, skip: unix);

    test('a PDF reader that crashes, is too large or is missing is an error', () async {
      // More than fits into a pipe, so writing it fails.
      file('p.pdf', '${pdf(['one'])}${' ' * (1 << 20)}');
      pdfReaderOverride = '${dir.path}/bin/reader';
      await expectLater(read('p.pdf'), fails('PDF files cannot be read on this device.'));
      for (final crash in [r'kill -ABRT $$', r'kill -SEGV $$', 'exit 101', 'exit 2']) {
        script('reader', crash);
        await expectLater(read('p.pdf'), fails('The file is damaged, or too complex to be read safely.'));
      }
      script('reader', 'exec cat /dev/zero');
      await expectLater(read('p.pdf'), fails('The file is too large.'));
      script('reader', 'echo why >&2; exit 2');
      await expectLater(read('p.pdf'), fails('why'));
    }, skip: unix);

    ChatFileReader reader({String? model = 'test-model', String? ocr, bool cloud = false, void Function(int, int)? onPage}) =>
        ChatFileReader(url: ollama.url, model: model, ocrModel: ocr, ocrCloud: cloud, onPage: onPage);
    Future<PdfText> extract(ChatFileReader reader, {PdfPages? pages}) => reader.readPages('p.pdf', '${dir.path}/p.pdf', pages: pages);
    List<Object> shown(PdfText pdf) => [for (final p in pdf.pages) (p.number, p.kind, p.text)];

    test('PDF pages are sent as text, scanned ones as a model reads them', () async {
      file('p.pdf', pdf(['one', '', 'three', '']));
      final progress = <int>[];
      final f = await reader(ocr: 'ocr-model', onPage: (page, last) {
        expect(last, 4);
        if (!progress.contains(page)) progress.add(page);
      }).read('p.pdf', '${dir.path}/p.pdf');
      expect(progress, [1, 2, 3, 4]);
      expect(f.media, isEmpty);
      expect(f.text, contains('--- Page 1 ---\none\n--- Page 2 (read from a picture, may have mistakes) ---\nread 1\n--- Page 3 ---\nthree'));
      expect(f.note, 'text of 4 pages, 2 read from pictures');

      // One request for each page, with only its picture.
      expect(ollama.pages, hasLength(2));
      for (final request in ollama.pages) {
        expect(request['model'], 'ocr-model');
        expect(request['think'], false);
        expect(request['options'], {'temperature': 0.0, 'num_ctx': 16384, 'num_predict': 8192});
        final message = (request['messages'] as List<dynamic>).single as Map<String, dynamic>;
        expect(message['role'], 'user');
        expect((message['images'] as List<dynamic>).single, startsWith('iVBORw0KGgo'));
      }

      // A model that cannot see can use what was read before, but the same
      // pages are read again to extract them with another model.
      ollama.capabilities = ['completion'];
      expect((await read('p.pdf')).text, contains('read 2'));
      expect(shown(await extract(reader(ocr: 'ocr-model'))).last, (4, PdfPageKind.ocr, 'read 2'));
      expect(ollama.pages, hasLength(2));
      ollama.capabilities = ['completion', 'vision'];
      expect(shown(await extract(reader(ocr: 'better'))).last, (4, PdfPageKind.ocr, 'read 4'));

      // A changed file is read again.
      file('p.pdf', pdf(['one', '', 'three', '', 'five']));
      expect(shown(await extract(reader(ocr: 'better')))[1], (2, PdfPageKind.ocr, 'read 5'));
    });

    test('pages of PDF files are checked; without a model that sees, scans are missing', () async {
      file('p.pdf', pdf(['one', '', 'three']));
      ollama.capabilities = ['completion'];
      final f = await read('p.pdf');
      expect(f.text, allOf(contains('--- Page 1 ---\none\n--- Page 3 ---\nthree'), contains('missing: 2.')));
      expect(f.note, 'text of 2 pages, 1 could not be read');
      Future<ChatFile> pages(int first, int last, {bool images = false}) =>
          reader().read('p.pdf', '${dir.path}/p.pdf', pages: (first: first, last: last), images: images);
      await expectLater(pages(2, 2), fails('may be scanned'));
      await expectLater(pages(2, 4), fails('Choose pages from 1 to 3, for example p.pdf#1.'));
      await expectLater(pages(0, 1), fails('Choose pages from 1 to 3'));
      await expectLater(pages(1, 1, images: true), fails('cannot see pictures'));
      expect(ollama.pages, isEmpty);
      // The text that is stored in a file needs no model, and no Ollama.
      final pdfText = await extract(ChatFileReader(url: 'http://127.0.0.1:1', model: null), pages: (first: 1, last: 1));
      expect(describePages(pdfText), '--- Page 1 ---\n\none');
    });

    test('":image" sends pictures of the pages', () async {
      file('p.pdf', pdf(['one', '', 'three']));
      final f = await reader().read('p.pdf', '${dir.path}/p.pdf', images: true);
      expect(f.media, hasLength(3));
      expect(f.media, everyElement(startsWith('iVBORw0KGgo')));
      expect(f.text, allOf(contains('pages 1 to 3, in this order'), isNot(contains('one'))));
      expect(f.note, 'pictures of 3 pages');
      expect(ollama.pages, isEmpty);
      file('p.pdf', pdf(List.filled(21, '')));
      await expectLater(
        reader().read('p.pdf', '${dir.path}/p.pdf', images: true),
        fails('Only 20 of these pages can be sent as pictures. Choose fewer pages, for example p.pdf#1-20:image.'),
      );
    });

    test('problems with a page are shown and do not spoil the others', () async {
      file('p.pdf', pdf(List.filled(10, '')));
      ollama.onPage = (n) => switch (n) {
            1 => FakeOllama.answer('```text\nin a block\n```'),
            2 => FakeOllama.answer('[No text]'),
            3 => FakeOllama.answer('the same the same', reason: 'length'),
            4 => FakeOllama.answer('half', done: false), // the connection ended
            5 => null,
            6 => FakeOllama.answer(' ', reason: 'length'), // it only thought
            // Real answers of a model that cannot read the page.
            7 => FakeOllama.answer(''),
            8 => FakeOllama.answer('| | |\n|---|---|\n| | |'),
            9 => FakeOllama.answer('There is no text in the image.'),
            _ => FakeOllama.answer('గ్రామ సభ: no text'),
          };
      final result = await extract(reader());
      expect(shown(result), [
        (1, PdfPageKind.ocr, 'in a block'),
        (2, PdfPageKind.unsure, ''),
        (3, PdfPageKind.cutOff, 'the same the same'),
        (4, PdfPageKind.cutOff, 'half'),
        (5, PdfPageKind.unsure, ''),
        (6, PdfPageKind.unsure, ''),
        (7, PdfPageKind.unsure, ''),
        (8, PdfPageKind.unsure, ''),
        (9, PdfPageKind.unsure, ''),
        (10, PdfPageKind.ocr, 'గ్రామ సభ: no text'),
      ]);
      expect(result.error, isNull);
      final text = describePages(result);
      expect(text, contains('--- Page 1, read from a picture by test-model: check it for mistakes ---\n\nin a block'));
      for (final page in [2, 7, 8, 9]) {
        expect(text, contains('--- Page $page could not be read: The model found no text. The page may be empty, or'));
      }
      expect(text, contains('--- Page 3, read from a picture by test-model: not complete ---'));
      expect(text, contains('--- Page 5 could not be read: Ollama: out of memory ---'));
      expect(text, contains('--- Page 6 could not be read: The model gave no answer. ---'));

      // Only pages that were read well are not read again.
      ollama.onPage = FakeOllama.read;
      expect([for (final p in (await extract(reader())).pages) p.text], ['in a block', for (var i = 11; i <= 18; i++) 'read $i', 'గ్రామ సభ: no text']);
    });

    test('reading stops when Ollama keeps failing, and can go on later', () async {
      file('p.pdf', pdf(['one', ...List.filled(30, '')]));
      ollama.onPage = (n) => n == 1 ? FakeOllama.read(n) : null;
      final result = await extract(reader());
      expect(result.pages, hasLength(5));
      expect(ollama.pages, hasLength(4));
      expect(describePages(result), endsWith('--- Pages 6 to 31 were not read. Ollama: out of memory ---'));
      // A question is not answered from a part of the pages.
      await expectLater(read('p.pdf'), fails('out of memory'));
      expect(ollama.pages, hasLength(7), reason: 'page 2 is not read again');
    });

    test('stopping keeps the pages that were read', () async {
      file('p.pdf', pdf(List.filled(5, '')));
      late ChatFileReader r;
      r = reader(onPage: (page, _) {
        if (page == 3) r.cancel();
      });
      final result = await extract(r);
      expect(result.stopped, isTrue);
      expect(shown(result), [(1, PdfPageKind.ocr, 'read 1'), (2, PdfPageKind.ocr, 'read 2')]);
      expect(describePages(result), endsWith('--- Pages 3 to 5 were not read. ---'));
    });

    test('no page is sent to a cloud model without consent', () async {
      file('p.pdf', pdf(['']));
      ollama.models = [
        {'name': 'ocr-model', 'remote_host': 'https://ollama.com:443'},
      ];
      final result = await extract(reader(ocr: 'ocr-model'));
      expect(result.pages.single.error, contains('does not run on this computer'));
      expect(ollama.pages, isEmpty);
      await extract(reader(ocr: 'ocr-model', cloud: true));
      expect(ollama.pages, hasLength(1));
    });

    test('large PDF files are given to the reader in pieces, within the limit', () async {
      // Sparse files: only their length is large.
      void grow(int size) => (File('${dir.path}/p.pdf').openSync(mode: FileMode.write)..truncateSync(size)).closeSync();
      script('reader', r"""if [ "$1" = count ]; then n=$(wc -c); [ "$n" -eq 140000000 ] && printf 1; else cat > /dev/null; printf +text; fi""");
      pdfReaderOverride = '${dir.path}/bin/reader';
      grow(140000000);
      expect(shown(await extract(reader())), [(1, PdfPageKind.stored, 'text')]);
      grow((512 << 20) + 1);
      await expectLater(extract(reader()), fails('The file is too large: it can have at most 512 MB.'));
    }, skip: unix);

    test('a PDF file that changes while it is read is an error', () async {
      file('p.pdf', '%PDF');
      script('reader', r"""cat > /dev/null; echo more >> "$(dirname "$0")/../p.pdf"; printf 1""");
      pdfReaderOverride = '${dir.path}/bin/reader';
      await expectLater(extract(reader()), fails('The file was changed while it was being read.'));
    }, skip: unix);

    test('a page that crashes the PDF reader does not spoil the others', () async {
      file('p.pdf', '%PDF');
      script('reader', r"""case "$1 $2 $3" in
  "count "*) printf 3 ;;
  "text 1 1") printf +one ;;
  "text 3 3") printf +three ;;
  *) kill -ABRT $$ ;;
esac""");
      pdfReaderOverride = '${dir.path}/bin/reader';
      final result = await extract(reader());
      expect(shown(result), [(1, PdfPageKind.stored, 'one'), (2, PdfPageKind.missing, ''), (3, PdfPageKind.stored, 'three')]);
      expect(describePages(result), contains('--- Page 2 could not be read: The file is damaged, or too complex'));
    }, skip: unix);

    /// A file with [count] pages that were read, of about [tokens] each.
    PdfText book(int count, {int tokens = 1000, String letter = 'word '}) => PdfText(count: count, first: 1, last: count, pages: [
          for (var i = 1; i <= count; i++) PdfPage(i, PdfPageKind.stored, letter * (tokens * 3 ~/ letter.length)),
        ]);
    Summarizer summarizer({String request = '', Map<String, Object> options = const {'num_ctx': 8192}, void Function(int, int)? onPart}) =>
        Summarizer(url: ollama.url, model: 'test-model', options: options, allowCloud: false, request: request, onPart: onPart);

    /// Each page was sent once. (Long pages can be in pieces next to each
    /// other.)
    void expectAllPages(int count) {
      final sent = ollama.pagesSummarised;
      expect([for (final (i, p) in sent.indexed) if (i == 0 || sent[i - 1] != p) p], [for (var i = 1; i <= count; i++) i]);
    }

    test('a short file is summarised at once, and nothing may be left out', () async {
      ollama.onSummary = (_, _) => FakeOllama.answer('```markdown\n# Summary\n\nOne (p. 1).\n```');
      final result = await summarizer(request: 'in Telugu, see @p.pdf', options: {'num_ctx': 8192, 'top_k': 5, 'think': 'high'}).summarize(book(3));
      expect((result.text, result.requests, result.cutOff), ('# Summary\n\nOne (p. 1).', 1, false));
      final request = ollama.summaries.single;
      expect((request['truncate'], request['shift'], request['think']), (false, false, false));
      expect(request['options'], {'temperature': 0.2, 'num_ctx': 8192, 'num_predict': 2048, 'top_k': 5});
      expect(FakeOllama.textOf(request), allOf(contains('Summarise this document'), endsWith('in Telugu, see @p.pdf')));
      expectAllPages(3);
    });

    test('a long file is summarised in parts, which are combined', () async {
      final progress = <(int, int)>[];
      final result = await summarizer(onPart: (n, count) => progress.add((n, count))).summarize(book(20));
      final parts = result.requests;
      expect(parts, greaterThan(3));
      expect(progress, [for (var i = 1; i <= parts; i++) (i, parts)]);
      expect(ollama.summaries, hasLength(parts + 1));
      expect(result.text, 'Summary ${parts + 1}.');
      expectAllPages(20);
      final last = FakeOllama.textOf(ollama.summaries.last);
      expect(last, contains('summaries of all parts'));
      for (var i = 1; i <= parts; i++) {
        expect(last, contains('Summary $i.'));
      }
    });

    test('summaries that are too long together are combined in steps', () async {
      ollama.onSummary = (n, _) => FakeOllama.answer('S$n: ${'long ' * 900}');
      final result = await summarizer().summarize(book(40));
      expect(result.text, startsWith('S${ollama.summaries.length}:'));
      expectAllPages(40);
      // Every summary but the last was used once.
      final texts = ollama.summaries.map(FakeOllama.textOf).toList();
      expect(texts.where((t) => t.contains('summaries of parts')), isNotEmpty);
      expect(texts.where((t) => t.contains('summaries of all parts')), hasLength(1));
      for (var i = 1; i < texts.length; i++) {
        expect('\nS$i: '.allMatches(texts.join()), hasLength(1), reason: 'summary $i');
      }
    });

    test('text that Ollama refuses as too long is divided, not cut', () async {
      // A whole file, parts, and even a single page are refused.
      ollama.charsPerToken = 0.4;
      final text = [for (var i = 0; i < 1500; i++) 'w$i'].join(' ');
      final pdf = PdfText(count: 2, first: 1, last: 2, pages: [
        PdfPage(1, PdfPageKind.stored, text),
        PdfPage(2, PdfPageKind.stored, 'అఆఇ😀' * 300),
      ]);
      final result = await summarizer(options: {'num_ctx': 16384}).summarize(pdf);
      expect(result.error, isNull);
      expect(ollama.refused, greaterThan(1));
      expectAllPages(2);
      final sent = StringBuffer();
      for (final t in ollama.summaries.map(FakeOllama.textOf)) {
        for (final m in RegExp(r'--- Page \d+ ---\n([^]*?)\n(?=\n--- Page|</text>)').allMatches(t)) {
          sent.write(m[1]!.trimRight());
          if (!sent.toString().endsWith('😀')) sent.write(' ');
        }
      }
      expect('$sent'.replaceAll(RegExp(r'\s+'), ''), '${text.replaceAll(' ', '')}${'అఆఇ😀' * 300}');
    });

    test('long pages and Indian text are divided before they are sent', () async {
      final result = await summarizer().summarize(book(2, tokens: 20000));
      expect(result.text, isNotNull);
      expect(ollama.refused, 0);
      expectAllPages(2);
      expect(guessTokens('తెలుగు 123'), greaterThan(guessTokens('telugu abc')));
    });

    test('if a part fails, there is no summary; going on does not start again', () async {
      ollama.onSummary = (n, _) => n == 3 ? null : FakeOllama.answer('Summary $n.');
      final pdf = book(20);
      final failed = await summarizer().summarize(pdf);
      expect((failed.text, failed.error), (null, 'Ollama: out of memory'));
      expect(failed.parts.map((p) => p.text), ['Summary 1.', 'Summary 2.']);
      final shown = describeParts(pdf, failed);
      expect(shown, startsWith('This is not a summary of the whole file: it was not finished.'));
      expect(shown, contains('--- Pages 1 to ${failed.parts.first.last} ---\n\nSummary 1.'));
      expect(describeParts(pdf, Summary()), '');

      late Summarizer stopping;
      stopping = summarizer(onPart: (n, _) {
        if (n == 4) stopping.cancel();
      });
      final stopped = await stopping.summarize(pdf);
      expect((stopped.text, stopped.error, stopped.parts.length), (null, null, 3));
      expect(ollama.summaries, hasLength(4), reason: 'parts 1 and 2 are not asked for again');

      final done = await summarizer().summarize(pdf);
      expect(done.text, isNotNull);
      expect(ollama.summaries, hasLength(4 + done.requests - 3 + 1));
      // Another request is another summary.
      await summarizer(request: 'Only the costs').summarize(book(1));
      expect(FakeOllama.textOf(ollama.summaries.last), endsWith('Only the costs'));
    });

    test('summaries that end early are asked for again, shorter, or are errors', () async {
      int words() => int.parse(RegExp(r'at most (\d+) words').firstMatch(FakeOllama.textOf(ollama.summaries.last))![1]!);
      final asked = <int>[];
      ollama.onSummary = (n, _) {
        asked.add(words());
        return n < 3 ? FakeOllama.answer('too long', reason: 'length') : FakeOllama.answer('short');
      };
      final first = await summarizer().summarize(book(1));
      expect((first.text, first.cutOff), ('short', false));
      expect(asked, [204, 102, 51]);

      // The whole file: it is shown, with a warning. A part: text would be
      // missing without a sign of it.
      ollama.onSummary = (_, _) => FakeOllama.answer('too long', reason: 'length');
      final cut = await summarizer().summarize(book(2));
      expect((cut.text, cut.cutOff), ('too long', true));
      expect((await summarizer().summarize(book(20))).error, startsWith('The summary of the pages 1 to'));

      ollama.onSummary = (_, _) => FakeOllama.answer('half', done: false);
      expect((await summarizer().summarize(book(1, tokens: 500))).error, 'The connection to Ollama ended too early.');
      final before = ollama.summaries.length;
      ollama.onSummary = (_, _) => FakeOllama.answer('', reason: 'length'); // it only thought
      expect((await summarizer().summarize(book(1, tokens: 500))).error, 'The model gave no answer.');
      expect(ollama.summaries, hasLength(before + 1), reason: 'shorter would not help');
    });

    test('the context size, the version of Ollama and cloud models are checked', () async {
      Future<int> context([Map<String, Object> options = const {}]) async {
        ollama.summaries.clear();
        await summarizer(options: options, request: '$options ${ollama.details}').summarize(book(1));
        return (ollama.summaries.single['options'] as Map<String, dynamic>)['num_ctx'] as int;
      }

      expect(await context(), 8192, reason: 'the most that this model supports');
      expect(await context({'num_ctx': 4096}), 4096);
      ollama.details = {'parameters': 'num_ctx    6000\ntemperature 1'};
      expect(await context(), 6000);
      expect(await context({'num_ctx': 5000}), 5000);
      ollama.details = {'model_info': <String, Object>{}};
      expect(await context(), 16384);
      ollama.summaries.clear();
      expect((await summarizer(options: {'num_ctx': 2048}).summarize(book(1))).error, contains('at least 4096 tokens'));
      expect((await summarizer(request: 'x 1' * 9000).summarize(book(1))).error, contains('Your message is too long'));
      ollama.version = '0.12.5';
      expect((await summarizer(request: 'old').summarize(book(1))).error, contains('0.12.6 or newer'));
      ollama.version = '0.12.6';
      ollama.models = [
        {'name': 'test-model', 'remote_host': 'https://ollama.com:443'},
      ];
      expect((await summarizer(request: 'cloud').summarize(book(1))).error, contains('does not run on this computer'));
      expect(ollama.summaries, isEmpty);
    });

    test('a summary says what is missing and which page numbers are wrong', () {
      final pdf = PdfText(count: 30, first: 1, last: 8, pages: [
        PdfPage(1, PdfPageKind.stored, 'one'),
        PdfPage(2, PdfPageKind.ocr, 'two', model: 'm'),
        PdfPage(3, PdfPageKind.ocr, 'three', model: 'm'),
        PdfPage(4, PdfPageKind.missing, ''),
        PdfPage(5, PdfPageKind.unsure, ''),
        PdfPage(6, PdfPageKind.cutOff, 'six', model: 'm'),
        PdfPage(7, PdfPageKind.unsure, 'seven'),
        PdfPage(8, PdfPageKind.stored, ''), // empty
      ]);
      final text = describeSummary(pdf, Summary(text: 'A (p. 1, 2). B (p. 4) (pp. 6–9) (p. 12 and 2026)', requests: 3), 'm');
      expect(text, contains('\n\n---\n\nSummary by m of the pages 1 to 8 (the file has 30).'));
      expect(text, contains('in 3 parts'));
      expect(text, contains('could not be read: pages 4–5.'));
      expect(text, contains('missing or wrong: pages 6–7.'));
      expect(text, contains('can make mistakes: pages 2–3.'));
      expect(text, endsWith('so these references are wrong: 4, 9, 12, 2026.'));
      expect(describeSummary(pdf, Summary(text: '(p. 1)', requests: 1), 'm'), isNot(anyOf(contains('parts'), contains('references'))));
      expect(listPages([7, 1, 3, 2, 2]), '1–3, 7');
    });

    test('a question with files that do not fit is given back, not answered from a part', () async {
      Future<void> ask(String text, List<ChatFile> files) async {
        expect(store.send(text, files: files), isNull);
        while (store.current.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      final files = [ChatFile(name: 'a.txt', kind: ChatFileKind.text, text: 'Too long for this model')];
      await ask('What is in @a.txt?', files);
      expect(store.sessions, isEmpty);
      expect(Directory('$settingsDirectoryOverride/chats').listSync(), isEmpty);
      expect(store.current.returned!.text, 'What is in @a.txt?');
      expect(store.current.returned!.reason, allOf(contains('was not answered'), contains('11717 tokens')));

      await ask('Hello', []);
      expect(ollama.chats.single, isNot(contains('truncate')), reason: 'other chats go on as before');
      await ask('And @a.txt?', files);
      expect(store.current.messages.map((m) => m.text), ['Hello', 'An answer']);
      await ask('Thanks', []);
      expect(store.current.messages, hasLength(4));
    });

    test('pages of a PDF file can be named', () {
      file('a.pdf', '');
      file('my book.PDF', '');
      file('x#1.txt', '');
      List<Object?> found(String text) => [for (final m in findMentions(text, folder: dir.path)) (m.name, m.pages, m.images)];
      expect(found('@a.pdf#3-7, @a.pdf#2. and @a.pdf'), [
        ('a.pdf#3-7', (first: 3, last: 7), false),
        ('a.pdf#2', (first: 2, last: 2), false),
        ('a.pdf', null, false),
      ]);
      expect(found('(@"my book.PDF"#1-2) @"my book.PDF#4" @x#1.txt'), [
        ('my book.PDF#1-2', (first: 1, last: 2), false),
        ('my book.PDF#4', (first: 4, last: 4), false),
        ('x#1.txt', null, false),
      ]);
      expect(found('@a.pdf:image @a.pdf#2:image, @"my book.PDF":image @"my book.PDF"#1-2:image.'), [
        ('a.pdf:image', null, true),
        ('a.pdf#2:image', (first: 2, last: 2), true),
        ('my book.PDF:image', null, true),
        ('my book.PDF#1-2:image', (first: 1, last: 2), true),
      ]);
      expect(() => found('@b.pdf:image'), fails('b.pdf:image'));
      expect(() => found('@b.pdf#1'), fails('b.pdf#1'));
    });

    test('files are sent again with later messages; media are not saved', () async {
      Future<void> answered() async {
        while (store.current.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }

      settings.aiOptions = {'temperature': 0.5, 'think': 'high'};
      final files = [
        ChatFile(name: 'a.txt', kind: ChatFileKind.text, text: 'notes'),
        ChatFile(name: 'p.png', kind: ChatFileKind.picture, text: 'A picture.', media: ['cA==']),
      ];
      expect(store.send('Look at @a.txt and @p.png', files: files), isNull);
      await answered();
      store.send('And now?');
      await answered();
      for (final chat in ollama.chats) {
        final message = (chat['messages'] as List<dynamic>)[1] as Map<String, dynamic>;
        expect(message['content'], contains('<file name="a.txt">\nnotes\n</file>'));
        expect(message['images'], ['cA==']);
        expect(chat['options'], {'temperature': 0.5});
        expect(chat['think'], 'high');
      }
      expect(jsonEncode(ollama.chats.last), isNot(contains('Let me see')), reason: 'thinking is not sent again');

      store.reload();
      store.open(store.sessions.single);
      final [question, answer, ...] = store.current.messages;
      expect(question.files.map((f) => f.expired), [false, true]);
      expect([answer.thinking, answer.tokens, answer.context, answer.cutOff], ['Let me see', 1024, 4096, true]);
      store.send('Again');
      await answered();
      final message = (ollama.chats.last['messages'] as List<dynamic>)[1] as Map<String, dynamic>;
      expect(message['images'], isNull);
      expect(message['content'], allOf(contains('notes'), contains('no longer attached')));
    });

    test('nothing is sent to a model that has become a cloud model', () async {
      Future<ChatMessage> answer() async {
        store.newChat();
        store.send('Private');
        final chat = store.current;
        for (var i = 0; i < 200 && chat.busy; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        return chat.messages.last;
      }

      ollama.models = [
        {'name': 'test-model', 'remote_host': 'https://ollama.com:443'},
      ];
      expect((await answer()).error, contains('does not run on this computer'));
      expect(ollama.chats, isEmpty);
      settings.setModel('test-model', cloud: true); // the user agreed
      expect((await answer()).text, 'An answer');
      expect(ollama.chats, hasLength(1));
    });

    test('a message that is too long stays out of the chat', () {
      final big = ChatFile(name: 'big', kind: ChatFileKind.text, text: 'x' * (5 << 20));
      expect(store.send('Read @big', files: [big]), contains('too long'));
      expect(store.sessions, isEmpty);
    });
  }, skip: skip);

  test('the PDF reader is only looked for in the app', () {
    expect(pdfReaderIn('/opt/akshara', 'linux'), '/opt/akshara/lib/akshara-pdf');
    expect(pdfReaderIn(r'C:\Akshara', 'windows'), r'C:\Akshara\akshara-pdf.exe');
    expect(pdfReaderIn('/Applications/Akshara.app/Contents/MacOS', 'macos'), '/Applications/Akshara.app/Contents/MacOS/akshara-pdf');
    expect([for (final s in ['android', 'ios', 'fuchsia']) pdfReaderIn('/x', s)], [null, null, null]);
  });

  test('only valid parameters are used', () {
    settings.aiOptions = {'temperature': 3, 'top_k': 1.5, 'num_ctx': 8192, 'think': 'maybe', 'other': 1};
    expect(settings.aiOptions, {'num_ctx': 8192});
    settings.aiOptions = {};
  });

  test('cloud models are known', () {
    settings.setModel('copy', cloud: true);
    expect(settings.aiModelIsCloud, isTrue);
    settings.setModel('llama3.2:3b', cloud: false);
    expect(settings.aiModelIsCloud, isFalse);
    settings.aiModel = 'gpt-oss:120b-cloud';
    expect(settings.aiModelIsCloud, isTrue);
  });

  group('the app', () {
    Future<void> settle(WidgetTester tester, [bool Function()? done]) async {
      for (var i = 0; i < 100 && (i < 5 || !(done?.call() ?? true)); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 150));
      }
      if (done != null) expect(done(), isTrue);
    }

    Future<void> open(WidgetTester tester, void Function(BuildContext) show) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => show(c), child: const Text('open'))))));
      await tester.tap(find.text('open'));
      await settle(tester);
    }

    testWidgets('suggests and sends a file and shows the context used', (tester) async {
      await tester.runAsync(begin);
      file('zebra notes.txt', 'striped');
      ollama.tokens = 4000;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: Align(child: SizedBox(width: 380, child: ChatPanel(onNewDocument: (_) {}, onClose: () {}, folder: dir.path)))),
      ));
      expect(find.textContaining('Context used: shown after'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'Read @missing.txt');
      await settle(tester);
      await tester.tap(find.byTooltip('Send'));
      await settle(tester);
      expect(find.text('File not found: missing.txt'), findsOneWidget);
      expect(store.current.messages, isEmpty);

      await tester.enterText(find.byType(TextField), 'Summarise @zebra');
      await settle(tester, () => find.text('zebra notes.txt').evaluate().isNotEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Summarise @"zebra notes.txt" ');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester, () => find.text('An answer').evaluate().isNotEmpty && !store.current.busy);

      expect(jsonEncode(ollama.chats.single), contains('striped'));
      expect(find.text('zebra notes.txt'), findsOneWidget);
      expect(find.text('Context used: 98% (4000 of 4096 tokens)'), findsOneWidget);
      expect(find.byTooltip(RegExp('almost full')), findsOneWidget);
      expect(find.textContaining('ended early'), findsOneWidget);
      expect(find.text('Let me see'), findsNothing);
      await tester.tap(find.text('Thinking'));
      await tester.pump();
      expect(find.text('Let me see'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(end);
    });

    testWidgets('parameters are checked and saved', (tester) async {
      await tester.runAsync(begin);
      ollama.capabilities = ['completion'];
      await open(tester, showModelParameters);
      await settle(tester, () => find.textContaining('supports up to 8192').evaluate().isNotEmpty);
      expect(find.textContaining('cannot think'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('temperature')), '5');
      await tester.pump();
      expect(find.text('Enter a number from 0 to 2.'), findsOneWidget);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
      await tester.enterText(find.byKey(const ValueKey('temperature')), '0,7');
      await tester.enterText(find.byKey(const ValueKey('num_ctx')), '8192');
      await tester.tap(find.byType(DropdownButton<String?>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Off').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(settings.aiOptions, {'temperature': 0.7, 'num_ctx': 8192, 'think': 'off'});

      await tester.tap(find.text('open'));
      await settle(tester);
      await tester.tap(find.text('Use defaults'));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(settings.aiOptions, isEmpty);
      await tester.runAsync(end);
    });

    testWidgets('a model that has become a cloud model is no longer chosen', (tester) async {
      await tester.runAsync(begin);
      ollama.models = [
        {'name': 'test-model', 'remote_host': 'https://ollama.com:443'},
      ];
      await open(tester, showAssistSettings);
      await settle(tester, () => settings.aiModel == null);
      expect(settings.aiModel, isNull);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.runAsync(end);
    });

    testWidgets('the text of a PDF file is extracted and is not sent to the model', (tester) async {
      await tester.runAsync(begin);
      final lines = List.filled(3000, '1. one # two').join('\n');
      ollama.onPage = (_) => FakeOllama.answer(lines);
      file('p.pdf', pdf(['', '']));
      int? opened;
      (String, bool)? inserted;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ChatPanel(
            onNewDocument: (doc) => opened = doc,
            onInsert: (text, {required plain}) => inserted = (text, plain),
            folder: dir.path,
          ),
        ),
      ));
      expect(find.text('Extract text'), findsNothing);
      await tester.enterText(find.byType(TextField), '@p.pdf#1');
      await tester.pump();
      await tester.tap(find.text('Extract text'));
      await settle(tester, () => find.text('Extract text: @p.pdf#1').evaluate().isNotEmpty);
      expect(ollama.pages, hasLength(1));
      expect(find.textContaining('Only the beginning is shown.'), findsOneWidget);
      final result = store.current.messages.last;
      expect(result.text, endsWith(lines));

      // Each line stays as it is.
      await tester.ensureVisible(find.text('New document'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New document'));
      final blocks = (core({'op': 'writer.get', 'doc': opened}) as Map<String, dynamic>)['blocks'] as List<dynamic>;
      expect(blocks, hasLength(3002));
      expect((blocks.last as Map<String, dynamic>)['kind'], 'normal');
      core({'op': 'close', 'doc': opened});
      await tester.tap(find.text('Insert into document'));
      expect(inserted, (result.text, true));

      await tester.runAsync(() async {
        store.send('Hello');
        while (store.current.busy) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect((ollama.chats.single['messages'] as List<dynamic>).map((m) => (m as Map<String, dynamic>)['content']).skip(1), ['Hello']);
        store.reload();
        expect(store.sessions.single.messages.map((m) => m.aside), [true, true, false, false]);
      });
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(end);
    });

    testWidgets('a PDF file is summarised, and a message that does not fit comes back', (tester) async {
      await tester.runAsync(begin);
      file('p.pdf', pdf(['one', '']));
      file('a.txt', 'Too long for this model');
      ollama.onSummary = (_, _) => FakeOllama.answer('# Summary\n\nOne (p. 1).');
      int? opened;
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatPanel(onNewDocument: (doc) => opened = doc, folder: dir.path))));
      Future<void> write(String text) async {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump();
      }

      await write('@p.pdf @a.txt');
      await tester.tap(find.text('Summarise'));
      await tester.pump();
      expect(find.textContaining('Only PDF files can be summarised'), findsOneWidget);

      await write('@p.pdf only the costs');
      await tester.tap(find.text('Summarise'));
      await settle(tester, () => find.text('New document').evaluate().isNotEmpty);
      expect(find.text('Summarise: @p.pdf only the costs'), findsWidgets); // also the name of the chat
      final text = FakeOllama.textOf(ollama.summaries.single);
      expect(text, allOf(contains('--- Page 1 ---\none'), contains('--- Page 2 (read from a picture, may have mistakes) ---\nread 1')));
      expect(text, endsWith('@p.pdf only the costs'));
      final summary = store.current.messages.last;
      expect(summary.aside, isFalse);
      expect(summary.text, allOf(startsWith('# Summary'), contains('mistakes: pages 2.')));
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
      await tester.ensureVisible(find.text('New document'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('New document'));
      final blocks = (core({'op': 'writer.get', 'doc': opened}) as Map<String, dynamic>)['blocks'] as List<dynamic>;
      expect((blocks.first as Map<String, dynamic>)['kind'], 'heading');
      core({'op': 'close', 'doc': opened});

      await write('Look at @a.txt now');
      await tester.tap(find.byTooltip('Send'));
      await settle(tester, () => find.textContaining('was not answered').evaluate().isNotEmpty);
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, 'Look at @a.txt now');
      expect(find.textContaining('was not answered'), findsOneWidget);
      expect(store.current.messages, hasLength(2));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(end);
    });

    testWidgets('a cloud model for scanned pages needs consent', (tester) async {
      await tester.runAsync(begin);
      ollama.models = [
        {'name': 'test-model'},
        {'name': 'far', 'remote_host': 'https://ollama.com:443'},
      ];
      settings.setOcrModel('gone', cloud: false);
      await open(tester, showAssistSettings);
      await settle(tester, () => find.text('gone').evaluate().isNotEmpty);
      expect(settings.ocrModel, 'gone', reason: 'it is never changed automatically');
      Future<void> choose(String answer) async {
        await tester.ensureVisible(find.text(settings.ocrModel!));
        await tester.tap(find.text(settings.ocrModel!));
        await tester.pumpAndSettle();
        await tester.tap(find.text('far (cloud)').last);
        await tester.pumpAndSettle();
        expect(find.textContaining('sends pictures of scanned pages'), findsOneWidget);
        await tester.tap(find.text(answer));
        await tester.pumpAndSettle();
      }

      await choose('Cancel');
      expect(settings.ocrModel, 'gone');
      await choose('Use cloud model');
      expect((settings.ocrModel, settings.ocrModelIsCloud, settings.aiModelIsCloud), ('far', true, false));
      expect(find.text(ocrCloudWarning()), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      settings.setOcrModel(null, cloud: false);
      await tester.runAsync(end);
    });

    testWidgets('files that are too large together are not sent', (tester) async {
      await tester.runAsync(begin);
      // Two files are less than the limit and three are more.
      script('reader', r"""if [ "$1" = count ]; then printf 1; else echo read >> "$(dirname "$0")/read"; exec head -c 11000000 /dev/zero; fi""");
      // Only pictures can be that large.
      pdfReaderOverride = '${dir.path}/bin/reader';
      for (final name in ['a', 'b', 'c', 'd']) {
        file('$name.pdf', '%PDF');
      }
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatPanel(onNewDocument: (_) {}, folder: dir.path))));
      await tester.enterText(find.byType(TextField), '@a.pdf:image @b.pdf:image @c.pdf:image @d.pdf:image now');
      await tester.tap(find.byTooltip('Send'));
      await settle(tester, () => find.textContaining('too long').evaluate().isNotEmpty);
      expect(find.textContaining('The chat with its files is too long'), findsOneWidget);
      expect(File('${dir.path}/bin/read').readAsLinesSync(), hasLength(3), reason: 'reading stops at the limit');
      expect(ollama.chats, isEmpty);
      await tester.runAsync(end);
    }, skip: unix);

    testWidgets('a cloud model is only used after a warning', (tester) async {
      await tester.runAsync(begin);
      ollama.models = [
        {'name': 'a-copy', 'remote_host': 'https://ollama.com:443'},
        {'name': 'local:1b'},
      ];
      settings.aiModel = null;
      await open(tester, showAssistSettings);
      await settle(tester, () => settings.aiModel != null);
      expect(settings.aiModel, 'local:1b', reason: 'a cloud model is never chosen automatically');

      Future<void> choose(String answer) async {
        await tester.ensureVisible(find.text('local:1b'));
        await tester.tap(find.text('local:1b'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('a-copy (cloud)').last);
        await tester.pumpAndSettle();
        expect(find.textContaining('a-copy does not run on this computer'), findsOneWidget);
        await tester.tap(find.text(answer));
        await tester.pumpAndSettle();
      }

      await choose('Cancel');
      expect(settings.aiModel, 'local:1b');
      await choose('Use cloud model');
      expect(settings.aiModel, 'a-copy');
      expect(find.text(cloudWarning()), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      await tester.pumpWidget(MaterialApp(home: Scaffold(body: ChatPanel(onNewDocument: (_) {}))));
      expect(find.text(cloudWarning()), findsOneWidget);
      await tester.runAsync(end);
    });
  }, skip: skip);
}
