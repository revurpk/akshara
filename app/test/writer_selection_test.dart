// Selecting, copying, deleting, typing over and formatting text across
// paragraphs, with the keyboard shortcuts of Windows and a mouse.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:akshara/core/document.dart';
import 'package:akshara/core/native.dart';
import 'package:akshara/core/paths.dart';
import 'package:akshara/l10n/l10n.dart';
import 'package:akshara/writer/writer_page.dart';

import 'helpers.dart';

void main() {
  final skip = useBuiltCore() == null;
  final windows = TargetPlatformVariant.only(TargetPlatform.windows);
  final desktops = TargetPlatformVariant.desktop();

  setUpAll(() {
    settingsDirectoryOverride = Directory.systemTemp.createTempSync('akshara-test-').path;
  });

  late OpenDoc doc;
  String? clipboard;

  Future<void> open(WidgetTester tester, String markdown, {void Function(int doc)? prepare}) async {
    setLanguage(AppLanguage.en);
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    clipboard = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          clipboard = (call.arguments as Map)['text'] as String?;
        case 'Clipboard.getData':
          return clipboard == null ? null : {'text': clipboard};
        case 'Clipboard.hasStrings':
          return {'value': clipboard != null};
      }
      return null;
    });
    addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final r = core({'op': 'new_markdown', 'text': markdown}) as Map<String, dynamic>;
    doc = OpenDoc(r['doc'] as int, DocKind.writer, null);
    addTearDown(() => core({'op': 'close', 'doc': doc.handle}));
    prepare?.call(doc.handle);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: WriterPage(doc: doc))));
    await tester.pumpAndSettle();
  }

  List<dynamic> blocks() => (core({'op': 'writer.get', 'doc': doc.handle}) as Map<String, dynamic>)['blocks'] as List;

  String textOf(dynamic para) => ((para as Map)['runs'] as List).map((r) => (r as Map)['text']).join();

  List<String> texts() => [
        for (final b in blocks())
          if ((b as Map)['type'] == 'paragraph') textOf(b) else '<${b['type']}>',
      ];

  EditableTextState focused(WidgetTester tester) =>
      tester.stateList<EditableTextState>(find.byType(EditableText)).firstWhere((e) => e.widget.focusNode.hasFocus);

  (String, int) caret(WidgetTester tester) {
    final c = focused(tester).widget.controller;
    return (c.text, c.selection.extentOffset);
  }

  WriterPageState page(WidgetTester tester) => tester.state<WriterPageState>(find.byType(WriterPage));

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key,
      {bool ctrl = false, bool shift = false, int times = 1}) async {
    for (var i = 0; i < times; i++) {
      // Shift is pressed anew each time: the simulated macOS keyboard
      // forgets it when another field gets the focus.
      if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(key);
      if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<String?> copy(WidgetTester tester) async {
    clipboard = null;
    final key = defaultTargetPlatform == TargetPlatform.macOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(key);
    await tester.pumpAndSettle();
    return clipboard;
  }

  /// Where the character at [offset] of paragraph [para] is on the screen.
  Offset at(WidgetTester tester, int para, int offset) {
    final box = tester.state<EditableTextState>(find.byType(EditableText).at(para)).renderEditable;
    return box.localToGlobal(box.getLocalRectForCaret(TextPosition(offset: offset)).center);
  }

  Future<TestGesture> drag(WidgetTester tester, Offset from, Offset to) async {
    final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await g.moveTo(Offset.lerp(from, to, 0.5)!);
    await tester.pump();
    await g.moveTo(to);
    await tester.pump();
    return g;
  }

  testWidgets('Left and Right go through paragraph ends, empty ones too', (tester) async {
    await open(tester, 'ab\n\ncd');
    core({'op': 'writer.split', 'doc': doc.handle, 'para': {'block': 0}, 'at': 2});
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: WriterPage(doc: doc))));
    await tester.pumpAndSettle();
    expect(texts(), ['ab', '', 'cd']);
    await press(tester, LogicalKeyboardKey.arrowRight, times: 3);
    expect(caret(tester), ('', 0));
    await press(tester, LogicalKeyboardKey.arrowRight, times: 2);
    expect(caret(tester), ('cd', 1));
    await press(tester, LogicalKeyboardKey.arrowLeft, times: 3);
    expect(caret(tester), ('ab', 2));
    // Up and Down pass through the empty paragraph and keep the column.
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(caret(tester), ('', 0));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(caret(tester), ('cd', 2));
    await press(tester, LogicalKeyboardKey.arrowUp, times: 2);
    expect(caret(tester), ('ab', 2));
  }, skip: skip, variant: desktops);

  testWidgets('fast key presses without a frame in between are not lost', (tester) async {
    await open(tester, 'a\n\nb\n\nc\n\nd');
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await tester.pumpAndSettle();
    expect(caret(tester), ('d', 0));
  }, skip: skip, variant: windows);

  testWidgets('Shift with the arrow keys selects across paragraphs and back', (tester) async {
    await open(tester, 'one\n\ntwo\n\nthree');
    await press(tester, LogicalKeyboardKey.arrowRight, times: 2);
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true, times: 4);
    expect(await copy(tester), 'e\ntw');
    await press(tester, LogicalKeyboardKey.arrowDown, shift: true);
    expect(await copy(tester), startsWith('e\ntwo\nt'));
    await press(tester, LogicalKeyboardKey.arrowUp, shift: true);
    expect(await copy(tester), 'e\ntw');
    await press(tester, LogicalKeyboardKey.arrowLeft, shift: true, times: 3);
    expect(page(tester).range.value, isNull, reason: 'back in one paragraph');
    expect(await copy(tester), 'e');
    // Past the anchor, the other way.
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true, times: 2);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(caret(tester), ('two', 1), reason: 'Right collapses to the end');
    await press(tester, LogicalKeyboardKey.arrowLeft, shift: true, times: 2);
    expect(await copy(tester), '\nt');
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(caret(tester), ('one', 3), reason: 'Left collapses to the start');
  }, skip: skip, variant: desktops);

  testWidgets('words, lines and the document with Ctrl, Shift, Home and End', (tester) async {
    await open(tester, 'one two\n\nthree four\n\nfive');
    await press(tester, LogicalKeyboardKey.end);
    await press(tester, LogicalKeyboardKey.arrowRight, ctrl: true);
    expect(caret(tester), ('three four', 0));
    await press(tester, LogicalKeyboardKey.arrowLeft, ctrl: true, shift: true, times: 2);
    expect(await copy(tester), 'two\n');
    await press(tester, LogicalKeyboardKey.home, shift: true);
    expect(await copy(tester), 'one two\n');
    await press(tester, LogicalKeyboardKey.end, ctrl: true, shift: true);
    expect(await copy(tester), 'three four\nfive');
    await press(tester, LogicalKeyboardKey.home, ctrl: true, shift: true);
    expect(await copy(tester), 'one two\n');
    await press(tester, LogicalKeyboardKey.home, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowDown, ctrl: true, shift: true, times: 2);
    expect(await copy(tester), 'one two\nthree four\n');
    await press(tester, LogicalKeyboardKey.pageDown, shift: true);
    expect(await copy(tester), startsWith('one two\nthree four\n'));
  }, skip: skip, variant: windows);

  testWidgets('Ctrl+A selects the whole document, and Delete and undo work on it', (tester) async {
    await open(tester, '# Title\n\none\n\n| a | b |\n|---|---|\n| c | d |\n\nlast',
        prepare: (d) => core({'op': 'writer.insert_page_break', 'doc': d, 'at': 0}));
    final before = texts();
    expect(before.first, '<page_break>');
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    expect(await copy(tester), 'Title\none\na\tb\nc\td\nlast');
    await press(tester, LogicalKeyboardKey.delete);
    expect(texts(), ['']);
    expect(caret(tester), ('', 0));
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(texts(), before);
    // A caret key ends the selection at its edge.
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(caret(tester), ('last', 4));
    expect(page(tester).range.value, isNull);
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowLeft, shift: true);
    expect(await copy(tester), endsWith('\nlas'));
  }, skip: skip, variant: windows);

  testWidgets('typing replaces the selection, as one undo step', (tester) async {
    await open(tester, 'one\n\ntwo\n\nthree');
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowDown, shift: true, times: 2);
    final field = focused(tester);
    final end = field.widget.controller.selection.extentOffset;
    expect(field.widget.controller.text, 'three');
    void type(String text, int caret) => tester.testTextInput
        .updateEditingValue(TextEditingValue(text: text, selection: TextSelection.collapsed(offset: caret)));
    type('three'.replaceRange(end, end, 'X'), end + 1);
    await tester.pumpAndSettle();
    final merged = 'oX${'three'.substring(end)}';
    expect(texts(), [merged]);
    expect(caret(tester), (merged, 2));
    type(merged.replaceRange(2, 2, 'Y'), 3);
    await tester.pumpAndSettle();
    expect(texts(), [merged.replaceRange(2, 2, 'Y')]);
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(texts(), ['one', 'two', 'three']);
  }, skip: skip, variant: windows);

  testWidgets('an input method can compose over the selection', (tester) async {
    await open(tester, '- one\n\ntwo\n\n| a | b |\n|---|---|\n| c | d |\n\nthree');
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.end, ctrl: true, shift: true);
    final field = focused(tester);
    expect(field.widget.controller.text, 'three');
    tester.testTextInput.log.clear();
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: 'threeん',
      selection: TextSelection.collapsed(offset: 6),
      composing: TextRange(start: 5, end: 6),
    ));
    await tester.pumpAndSettle();
    expect(texts(), ['oん']);
    expect(focused(tester), same(field), reason: 'the field moved to the remaining paragraph');
    expect(field.widget.controller.value.composing, const TextRange(start: 1, end: 2));
    final calls = tester.testTextInput.log.map((c) => c.method);
    expect(calls, isNot(contains('TextInput.clearClient')), reason: 'that would end the composition');
    // The platform only ever hears of the final text, still composing.
    for (final call in tester.testTextInput.log.where((c) => c.method == 'TextInput.setEditingState')) {
      expect((call.arguments as Map)['text'], 'oん');
      expect((call.arguments as Map)['composingBase'], 1);
    }
  }, skip: skip, variant: windows);

  testWidgets('cut, paste and Enter work on paragraphs', (tester) async {
    await open(tester, 'one\n\ntwo\n\nthree');
    await press(tester, LogicalKeyboardKey.arrowRight, times: 2);
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true, times: 4);
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(clipboard, 'e\ntw');
    expect(texts(), ['ono', 'three']);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(texts(), ['one', 'two', 'three']);
    expect(caret(tester), ('two', 2));
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true, times: 3);
    await press(tester, LogicalKeyboardKey.enter);
    expect(texts(), ['one', 'tw', 'hree']);
    expect(caret(tester), ('hree', 0));
    await press(tester, LogicalKeyboardKey.backspace);
    expect(texts(), ['one', 'twhree']);
    // Delete at the end joins with the next paragraph.
    await press(tester, LogicalKeyboardKey.home, ctrl: true);
    await press(tester, LogicalKeyboardKey.end);
    await press(tester, LogicalKeyboardKey.delete);
    expect(texts(), ['onetwhree']);
    expect(caret(tester), ('onetwhree', 3));
  }, skip: skip, variant: windows);

  testWidgets('cut and paste keep the formatting', (tester) async {
    const md = '# Title\n\n- some **bold** text\n\n| a | b |\n|---|---|\n| c | d |\n\n> quoted';
    await open(tester, md);
    final before = blocks();
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(texts(), ['']);
    // Windows may hand the text back with its own line breaks.
    clipboard = clipboard!.replaceAll('\n', '\r\n');
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(blocks(), before);
    // Within a paragraph too.
    await press(tester, LogicalKeyboardKey.home, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowDown, ctrl: true);
    await press(tester, LogicalKeyboardKey.arrowRight, times: 5);
    await press(tester, LogicalKeyboardKey.arrowRight, shift: true, times: 4);
    await press(tester, LogicalKeyboardKey.keyX, ctrl: true);
    expect(clipboard, 'bold');
    await press(tester, LogicalKeyboardKey.home);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(blocks()[1]['runs'][0], {'text': 'bold', 'bold': true});
    // Plain with Ctrl+Shift+V, and when another app's text came since.
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true, shift: true);
    expect(blocks()[0]['runs'], [{'text': 'bold'}]);
    clipboard = 'other';
    await press(tester, LogicalKeyboardKey.keyV, ctrl: true);
    expect(texts(), ['boldother']);
  }, skip: skip, variant: windows);

  testWidgets('formatting applies to the whole selection and keeps it', (tester) async {
    await open(tester, 'one\n\ntwo\n\nthree');
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    expect(blocks().every((b) => b['runs'][0]['bold'] == true), isTrue);
    await tester.tap(find.byTooltip('Bulleted list'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(blocks().map((b) => b['kind']), everyElement('bullet'));
    expect(await copy(tester), 'one\ntwo\nthree');
    await press(tester, LogicalKeyboardKey.tab);
    expect(blocks().map((b) => b['level']), everyElement(1));
    await press(tester, LogicalKeyboardKey.keyB, ctrl: true);
    expect(blocks().any((b) => b['runs'][0]['bold'] == true), isFalse);
  }, skip: skip, variant: windows);

  testWidgets('the selection changes script and keeps its formatting', (tester) async {
    await open(tester, '**సత్య**మేవ జయతే\n\nనమస్తే, Akshara');
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await tester.ensureVisible(find.byTooltip('Convert text'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Convert text'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert script to देवनागरी'));
    await tester.pumpAndSettle();
    expect(texts(), ['सत्यमेव जयते', 'नमस्ते, Akshara']);
    final first = blocks().first['runs'] as List;
    expect([for (final r in first) (r['text'], r['bold'] == true)], [('सत्य', true), ('मेव जयते', false)]);
    expect(page(tester).range.value, isNotNull, reason: 'the converted text stays selected');

    // From the menu of the selection, into IAST; undo goes back.
    await tester.tapAt(at(tester, 1, 1), kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert text…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Romanize (IAST)'));
    await tester.pumpAndSettle();
    expect(texts(), ['satyameva jayate', 'namaste, Akshara']);
    expect(blocks().first['runs'][0]['bold'], isTrue);
    await press(tester, LogicalKeyboardKey.keyZ, ctrl: true);
    expect(texts(), ['सत्यमेव जयते', 'नमस्ते, Akshara']);

    // Without a selection, the paragraph of the caret.
    await tester.tapAt(at(tester, 1, 2));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Convert text'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Convert text'), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert script to ಕನ್ನಡ'));
    await tester.pumpAndSettle();
    expect(texts(), ['सत्यमेव जयते', 'ನಮಸ್ತೇ, Akshara']);
  }, skip: skip, variant: windows);

  testWidgets('dragging the mouse selects across paragraphs', (tester) async {
    await open(tester, 'first one\n\nsecond\n\nthird one');
    var g = await drag(tester, at(tester, 0, 6), at(tester, 2, 5));
    expect(page(tester).range.value, isNotNull, reason: 'shown while dragging');
    await g.up();
    await tester.pumpAndSettle();
    expect(await copy(tester), 'one\nsecond\nthird');
    expect(caret(tester), ('third one', 5));
    expect(focused(tester).widget.showCursor, isFalse);
    // A click ends it.
    await tester.tapAt(at(tester, 2, 5), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(page(tester).range.value, isNull);
    expect(focused(tester).widget.showCursor, isTrue);
    await tester.pump(const Duration(seconds: 1));
    // Upwards, and from the margin.
    final from = at(tester, 2, 0).translate(-40, 0);
    g = await drag(tester, from, at(tester, 1, 3));
    await g.up();
    await tester.pumpAndSettle();
    expect(await copy(tester), 'ond\n');
    // Shift+click moves the end.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.tapAt(at(tester, 0, 6), kind: PointerDeviceKind.mouse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(await copy(tester), 'one\nsecond\n');
  }, skip: skip, variant: desktops);

  testWidgets('double and triple clicks select words and paragraphs, also dragging', (tester) async {
    await open(tester, 'first one\n\nsecond two');
    final word = at(tester, 0, 7);
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(await copy(tester), 'one');
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(await copy(tester), 'first one');
    await tester.tapAt(word, kind: PointerDeviceKind.mouse);
    final g = await drag(tester, word, at(tester, 1, 2));
    await g.up();
    await tester.pumpAndSettle();
    expect(await copy(tester), 'one\nsecond');
  }, skip: skip, variant: windows);

  testWidgets('dragging below the window scrolls and goes on selecting', (tester) async {
    await open(tester, List.generate(80, (i) => 'P$i text').join('\n\n'));
    final g = await drag(tester, at(tester, 0, 0), const Offset(600, 899));
    final before = page(tester).range.value!.extent.para.block;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(page(tester).range.value!.extent.para.block, greaterThan(before + 3));
    await g.up();
    await tester.pumpAndSettle();
    expect(await copy(tester), startsWith('P0 text\nP1 text\n'));
  }, skip: skip, variant: windows);

  testWidgets('a right click on the selection keeps it and offers Cut', (tester) async {
    await open(tester, 'one\n\ntwo\n\nthree');
    final g = await drag(tester, at(tester, 0, 1), at(tester, 1, 2));
    await g.up();
    await tester.pumpAndSettle();
    await tester.tapAt(at(tester, 1, 1), kind: PointerDeviceKind.mouse, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cut'));
    await tester.pumpAndSettle();
    expect(clipboard, 'ne\ntw');
    expect(texts(), ['oo', 'three']);
    await press(tester, LogicalKeyboardKey.keyA, ctrl: true);
    await tester.pump();
    await tester.tapAt(at(tester, 0, 1));
    await tester.pumpAndSettle();
    expect(page(tester).range.value, isNull, reason: 'a tap with a finger ends it too');
  }, skip: skip, variant: windows);

  testWidgets('Up and Down stay in the column of a table', (tester) async {
    await open(tester, 'a long line of text above the table so that the caret can be over there\n\n'
        '| a | b |\n|---|---|\n| c | d |\n\nbelow');
    await tester.tapAt(at(tester, 1, 1), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(caret(tester), ('a', 1));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(caret(tester), ('c', 1));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(caret(tester).$1, 'below');
    await press(tester, LogicalKeyboardKey.arrowUp, times: 2);
    expect(caret(tester), ('a', 1));
  }, skip: skip, variant: windows);
}
