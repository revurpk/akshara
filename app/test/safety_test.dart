// Closing with unsaved changes, crash recovery and the update check.

import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:akshara/core/document.dart';
import 'package:akshara/core/native.dart';
import 'package:akshara/core/paths.dart';
import 'package:akshara/core/print_preview.dart';
import 'package:akshara/core/recovery.dart';
import 'package:akshara/core/update_check.dart';
import 'package:akshara/l10n/l10n.dart';
import 'package:akshara/main.dart';
import 'package:akshara/writer/writer_page.dart';

import 'helpers.dart';

OpenDoc newDoc(DocKind kind) {
  final r = core({'op': 'new', 'kind': kind.name}) as Map<String, dynamic>;
  return OpenDoc(r['doc'] as int, kind, null);
}

void write(OpenDoc doc, String text) {
  core({
    'op': 'writer.set_text',
    'doc': doc.handle,
    'para': {'block': 0},
    'text': text,
  });
  doc.refresh();
}

String textOf(int handle) {
  final blocks = (core({'op': 'writer.get', 'doc': handle}) as Map<String, dynamic>)['blocks'] as List<dynamic>;
  return [for (final r in (blocks.first as Map<String, dynamic>)['runs'] as List<dynamic>) (r as Map<String, dynamic>)['text']].join();
}

/// Signatures that are valid if they contain "signed VERSION".
class FakeSignatures extends ReleaseSignatures {
  const FakeSignatures({this.required = true});

  @override
  final bool required;

  @override
  AppVersion version(String signed) =>
      AppVersion.parse(RegExp(r'signed (\S+)').firstMatch(signed)?[1]) ?? (throw CoreError('invalid', 'not signed'));

  @override
  Future<String> checkFile(String signed, String path) async =>
      path.endsWith('good.exe') ? 'akshara-999.0.0-windows-x64-setup.exe' : throw CoreError('invalid', 'not part of it');
}

String signedNotes(String version) => '## New\\r\\n-----BEGIN AKSHARA RELEASE-----\\r\\nsigned $version\\r\\n-----END AKSHARA RELEASE-----\\r\\n';

void main() {
  final skip = useBuiltCore() == null ? 'native library not built' : null;
  late Directory dir;

  setUp(() {
    setLanguage(AppLanguage.en);
    dir = Directory.systemTemp.createTempSync('akshara-safety-');
    settingsDirectoryOverride = dir.path;
    final view = TestWidgetsFlutterBinding.ensureInitialized().platformDispatcher.views.first;
    view.physicalSize = const Size(1600, 1200);
    view.devicePixelRatio = 1.0;
  });

  tearDown(() {
    UpdateChecker.instance = UpdateChecker();
    dir.deleteSync(recursive: true);
  });

  /// Lets files and isolates (real time) finish and shows the result.
  Future<void> settle(WidgetTester tester, {int times = 10}) async {
    for (var i = 0; i < times; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<OpenDoc> openWriter(WidgetTester tester, String text) async {
    await tester.pumpWidget(const AksharaApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Writer'));
    await tester.pumpAndSettle();
    final doc = tester.widget<WriterPage>(find.byType(WriterPage)).doc;
    write(doc, text);
    await tester.pumpAndSettle();
    return doc;
  }

  group('closing the window', () {
    testWidgets('asks about unsaved changes and can be cancelled', (tester) async {
      final doc = await openWriter(tester, 'important');
      for (final (answer, response) in [('Cancel', AppExitResponse.cancel), ("Don't save", AppExitResponse.exit)]) {
        AppExitResponse? got;
        unawaited(tester.binding.handleRequestAppExit().then((r) => got = r));
        await tester.pumpAndSettle();
        expect(find.textContaining('Save changes to'), findsOneWidget);
        expect(got, isNull, reason: 'the app waits for the answer');
        // A second click on the close button must not close it either.
        expect(await tester.binding.handleRequestAppExit(), AppExitResponse.cancel);
        await tester.tap(find.text(answer));
        await settle(tester, times: 3);
        expect(got, response);
        expect(textOf(doc.handle), 'important');
      }
    }, skip: skip != null);

    testWidgets('does not ask without unsaved changes', (tester) async {
      await tester.pumpWidget(const AksharaApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Writer'));
      await tester.pumpAndSettle();
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
    }, skip: skip != null);

    testWidgets("Android's back button asks too", (tester) async {
      await openWriter(tester, 'important');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.textContaining('Save changes to'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(WriterPage), findsOneWidget);
    }, skip: skip != null);
  });

  group('recovery', () {
    List<String> files() => [
          for (final f in Directory('${dir.path}/recovery').listSync())
            if (!f.path.endsWith('.lock')) f.path.split(Platform.pathSeparator).last,
        ]..sort();

    test('copies changed documents until they are saved or closed', () async {
      final recovery = Recovery();
      expect(recovery.start(), isEmpty);
      final a = newDoc(DocKind.writer), b = newDoc(DocKind.writer), math = newDoc(DocKind.math);
      await recovery.update([a, b, math]);
      expect(files(), isEmpty);

      write(a, 'one');
      write(b, 'two');
      core({'op': 'math.set', 'doc': math.handle, 'source': 'a over b'});
      math
        ..markModified()
        ..refresh();
      expect(math.modified, isTrue, reason: 'refresh must not forget changes to a formula');
      await recovery.update([a, b, math]);
      expect(files(), hasLength(6));
      expect(a.modified, isTrue);
      if (!Platform.isWindows) {
        for (final f in files()) {
          expect(File('${dir.path}/recovery/$f').statSync().mode & 0x3F, 0, reason: 'only the user can read $f');
        }
      }

      await a.saveTo('${dir.path}/a.odt');
      b.close();
      recovery.forget(b);
      await recovery.update([a, math]);
      expect(files(), hasLength(2));
      await recovery.end([a, math]);
      expect(Directory('${dir.path}/recovery').listSync(), isEmpty);
    }, skip: skip);

    test('a document closed while it is copied leaves no copy', () async {
      final recovery = Recovery()..start();
      final doc = newDoc(DocKind.writer);
      write(doc, 'secret');
      final update = recovery.update([doc]);
      doc.close();
      recovery.forget(doc);
      await update;
      expect(files(), isEmpty);

      final other = newDoc(DocKind.writer);
      write(other, 'secret');
      unawaited(recovery.update([other]));
      await recovery.end([other]);
      expect(Directory('${dir.path}/recovery').listSync(), isEmpty);
    }, skip: skip);

    test('running sessions are left alone, ended ones are offered once', () async {
      // Locks are per process, so another one has to hold this one.
      final folder = Directory('${dir.path}/recovery')..createSync();
      for (final name in ['live-1.odt', 'dead-1.odt', 'dead-2.ods', 'other.txt', '.akshara-1.tmp']) {
        File('${folder.path}/$name').writeAsStringSync('x');
      }
      File('${folder.path}/dead-1.odt.json').writeAsStringSync('{"title": "My letter", "source": "/home/me/letter.odt"}');
      File('${folder.path}/dead-2.ods.json').writeAsStringSync('damaged');
      File('${folder.path}/.akshara-1.tmp').setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
      final holder = await Process.start('python3', [
        '-c',
        'import fcntl,sys\nf=open(sys.argv[1],"a")\nfcntl.lockf(f,fcntl.LOCK_EX)\nprint("locked",flush=True)\nsys.stdin.read()',
        '${folder.path}/live.lock',
      ]);
      await holder.stdout.first;
      final recovery = Recovery();
      final copies = recovery.start();
      expect(copies.map((c) => c.title), unorderedEquals(['My letter', 'dead-2.ods']));
      expect(copies.firstWhere((c) => c.title == 'My letter').source, '/home/me/letter.odt');
      for (final c in copies) {
        c.delete();
      }
      expect(files(), ['live-1.odt', 'other.txt']);
      await recovery.end([]);
      expect(File('${folder.path}/live.lock').existsSync(), isTrue);
      holder.kill();
      await holder.exitCode;
      expect(Recovery().start().single.title, 'live-1.odt');
    }, skip: !Platform.isLinux || Process.runSync('which', ['python3']).exitCode != 0);

    testWidgets('restores after a crash, as an unsaved document', (tester) async {
      // What a crashed session leaves behind.
      final folder = Directory('${dir.path}/recovery')..createSync();
      final lost = newDoc(DocKind.writer);
      write(lost, 'almost lost');
      final copy = '${folder.path}/crashed-7.odt';
      core({'op': 'snapshot', 'doc': lost.handle, 'path': copy, 'info': {'title': 'letter.odt', 'source': '${dir.path}/letter.odt'}});
      lost.close();

      await tester.pumpWidget(const AksharaApp());
      await settle(tester);
      expect(find.text('Restore unsaved changes?'), findsOneWidget);
      expect(find.textContaining('letter.odt'), findsOneWidget);
      await tester.tap(find.text('Restore'));
      await settle(tester, times: 25);
      final doc = tester.widget<WriterPage>(find.byType(WriterPage)).doc;
      expect(textOf(doc.handle), 'almost lost');
      expect(doc.modified, isTrue);
      expect(doc.path, isNull, reason: 'saving must ask before it replaces the original');
      expect(File(copy).existsSync(), isFalse);
      expect(files(), hasLength(2), reason: 'it is protected again');
    }, skip: skip != null);
  });

  test('old print files are deleted, new ones are kept', () {
    final old = Directory.systemTemp.createTempSync('akshara-pdf-');
    final recent = Directory.systemTemp.createTempSync('akshara-pdf-');
    final file = File('${old.path}/letter.pdf')..writeAsStringSync('x');
    if (Process.runSync('touch', ['-d', '2 days ago', old.path]).exitCode != 0) return;
    deleteOldPrintFiles();
    expect(file.existsSync(), isFalse);
    expect(recent.existsSync(), isTrue);
    recent.deleteSync();
  }, skip: !Platform.isLinux);

  group('update check', () {
    const current = AppVersion(0, 3, 4);
    var calls = 0;
    String answer(String tag, [String more = '']) => '{"tag_name": "$tag", "html_url": "https://evil.example/"$more}';

    UpdateChecker checker(FutureOr<String> Function() fetch) {
      calls = 0;
      return UpdateChecker(
        signatures: const FakeSignatures(required: false),
        fetch: () async {
          calls++;
          return fetch();
        },
      )..load(Settings.load(), current: current);
    }

    test('only plain versions of published releases are accepted', () {
      expect('${parseRelease(answer('v1.20.3')).version}', '1.20.3');
      for (final bad in [
        answer('v1.2'), answer('v1.2.3-beta'), answer('v1.2.3/../../evil'), answer('v1.2.3\\n'), answer('1.2.999999'),
        answer('v9.9.9', ', "prerelease": true'), answer('v9.9.9', ', "draft": true'), '[]', '{}', 'null', '{"tag_name": 5}', 'not json',
      ]) {
        expect(() => parseRelease(bad), throwsFormatException, reason: bad);
      }
      // The answer cannot choose the page.
      expect('${parseRelease(answer('v1.2.3')).version.page}', 'https://github.com/revurpk/akshara/releases/tag/v1.2.3');
      expect(latestReleaseApi.scheme, 'https');
    });

    test('versions are compared by number', () {
      int compare(String a, String b) => AppVersion.parse(a)!.compareTo(AppVersion.parse(b)!);
      expect(compare('0.3.10', '0.3.9'), isPositive);
      expect(compare('0.10.0', '0.9.9'), isPositive);
      expect(compare('1.0.0', '0.99.99'), isPositive);
      expect(compare('v1.2.3', '1.2.3'), isZero);
    });

    test('nothing is sent until the user agrees, then once a day', () async {
      final updates = checker(() => answer('v0.3.5'));
      await updates.checkIfDue();
      updates.automatic = false;
      await updates.checkIfDue();
      expect(calls, 0);
      updates.automatic = true;
      await pumpEventQueue();
      expect(calls, 1);
      expect('${updates.recommended}', '0.3.5');

      // After a restart: still known, and not due again.
      final restarted = checker(() => answer('v0.3.6'));
      expect('${restarted.recommended}', '0.3.5');
      await restarted.checkIfDue();
      expect(calls, 0);
      // A day later, or when the clock was wrong.
      for (final time in [DateTime.now().subtract(const Duration(days: 1, minutes: 1)), DateTime.now().add(const Duration(days: 900))]) {
        Settings.load().setValue('update_checked', time.millisecondsSinceEpoch);
        final due = checker(() => answer('v0.3.6'));
        await due.checkIfDue();
        expect(calls, 1);
        expect('${due.recommended}', '0.3.6');
      }
    });

    test('a failure is reported, keeps what is known and is not repeated at once', () async {
      final updates = checker(() => throw const SocketException('no network'))..automatic = true;
      await pumpEventQueue();
      expect(updates.error, contains('internet'));
      expect(updates.checking, isFalse);
      await updates.checkIfDue();
      expect(calls, 1);
      await updates.check(); // but the user can try again
      expect(calls, 2);
      final odd = checker(() => '<html>');
      await odd.check();
      expect(odd.error, contains('unexpected'));
      expect(odd.available, isNull);
    });

    test('same, older and skipped versions are not recommended', () async {
      for (final tag in ['v0.3.4', 'v0.3.3']) {
        final updates = checker(() => answer(tag));
        await updates.check();
        expect(updates.available, isNull, reason: tag);
      }
      var tag = 'v0.4.0';
      final updates = checker(() => answer(tag));
      await updates.check();
      updates.skip();
      expect(updates.recommended, isNull);
      expect(updates.available, isNotNull, reason: 'the About dialog still shows it');
      tag = 'v0.4.1';
      await updates.check();
      expect('${updates.recommended}', '0.4.1');
      updates.later();
      expect(updates.recommended, isNull);
    });

    test('only releases signed for their own version are recommended', () async {
      UpdateChecker signed(String reply) => UpdateChecker(signatures: const FakeSignatures(), fetch: () async => reply)..load(Settings.load(), current: current);
      String release(String tag, String notes) => answer(tag, ', "body": "$notes"');

      // A build without keys kept a plain number; it does not count.
      Settings.load().setValue('update_latest', '9.9.9');
      for (final reply in [
        answer('v9.9.9'),
        release('v9.9.9', 'signed 9.9.9'), // outside the signed part
        release('v9.9.9', signedNotes('0.3.5')), // an older release's signature
        release('v9.9.9', signedNotes('nothing')),
      ]) {
        final updates = signed(reply);
        expect(updates.available, isNull, reason: 'before: $reply');
        await updates.check();
        expect(updates.error, contains('not signed'), reason: reply);
        expect(updates.available, isNull, reason: reply);
        expect(updates.signed, isNull);
      }

      final updates = signed(release('v0.4.0', signedNotes('0.4.0')));
      await updates.check();
      expect(updates.error, isNull);
      expect('${updates.recommended}', '0.4.0');
      expect(updates.signed, isNot(contains('## New')), reason: 'only the signed part is kept');

      // After a restart it is checked again, not just believed.
      expect('${signed('').recommended}', '0.4.0');
      Settings.load().setValue('update_signed', 'changed');
      expect(signed('').available, isNull);
    });

    test('a later unsigned release does not replace a signed one', () async {
      var reply = answer('v0.4.0', ', "body": "${signedNotes('0.4.0')}"');
      final updates = UpdateChecker(signatures: const FakeSignatures(), fetch: () async => reply)..load(Settings.load(), current: current);
      await updates.check();
      reply = answer('v6.6.6');
      await updates.check();
      expect(updates.error, contains('not signed'));
      expect('${updates.available}', '0.4.0');
    });

    test('the signed part is found in release notes', () {
      final notes = signedNotes('1.2.3').replaceAll(r'\r\n', '\r\n');
      expect(signedPart('before\n$notes after'), allOf(startsWith('-----BEGIN'), endsWith('\n-----END AKSHARA RELEASE-----'), isNot(contains('\r'))));
      // Exactly what crates/release/tests/signatures.rs checks with real keys.
      final good = File('../crates/release/tests/data/good.txt').readAsStringSync();
      final expected = good.substring(good.indexOf('-----BEGIN'), good.lastIndexOf('-----') + 5);
      expect(signedPart(good.replaceAll('\n', '\r\n')), expected);
      expect(signedPart('no signature'), isNull);
      expect(signedPart(notes.replaceFirst('signed', 'x' * 40000)), isNull, reason: 'too long for the settings');
    });

    test('the core refuses the signatures of the test keys', () {
      const real = ReleaseSignatures();
      expect(real.required, isA<bool>());
      final notes = File('../crates/release/tests/data/good.txt').readAsStringSync();
      expect(signedPart(notes), isNotNull);
      expect(() => real.version(signedPart(notes)!), throwsA(isA<CoreError>()));
    }, skip: skip);

    test('Android users are told to copy their documents first', () {
      expect(updateWarning(android: true), contains('deletes the documents'));
      expect(updateWarning(android: false), isNull);
    });

    testWidgets('asks once, then recommends the update', (tester) async {
      calls = 0;
      UpdateChecker.instance = UpdateChecker(
        signatures: const FakeSignatures(),
        fetch: () async {
          calls++;
          return answer('v999.0.0', ', "body": "${signedNotes('999.0.0')}"');
        },
      );
      await tester.pumpWidget(const AksharaApp());
      await tester.pumpAndSettle();
      expect(find.text('Check for new versions automatically?'), findsOneWidget);
      expect(calls, 0);
      await tester.tap(find.text('Check automatically'));
      await tester.pumpAndSettle();
      expect(find.text('Check for new versions automatically?'), findsNothing);
      expect(find.textContaining('Akshara 999.0.0 is available'), findsOneWidget);
      expect(find.text('Get the update'), findsOneWidget);
      await tester.tap(find.text('Skip this version'));
      await tester.pumpAndSettle();
      expect(find.text('Get the update'), findsNothing);

      await tester.tap(find.byTooltip('About'));
      await tester.pumpAndSettle();
      expect(find.text('Akshara 999.0.0 is available. Updating is recommended.'), findsOneWidget);
      expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isTrue);
      await tester.tap(find.text('Check now'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.text('Check a downloaded file…'), findsOneWidget);
    }, skip: skip != null);
  });
}
