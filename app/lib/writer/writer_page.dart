// Akshara Writer: the word processor UI.
//
// The document model lives in Rust. Each paragraph is shown as its own
// multi-line text field whose controller paints the attributed runs; every
// edit is sent to the core, which owns undo/redo and file I/O. The caret and
// the selection belong to the page, not to the fields (doc_selection.dart).

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../assist/chat_panel.dart';
import '../assist/voice_button.dart';

import '../core/document.dart';
import '../core/fonts.dart';
import '../core/file_dialog.dart';
import '../core/native.dart';
import '../core/paths.dart';
import '../core/translit.dart';
import '../draw/mermaid_dialog.dart';
import '../draw/shape_editor.dart';
import '../draw/shape_paint.dart';
import 'doc_selection.dart';
import 'page_dialogs.dart';
import 'page_look.dart';
import 'style_dialogs.dart';
import '../core/print_preview.dart';
import 'page_view.dart';
import 'para_field.dart';
import 'print_job.dart';

/// Address of a paragraph (top-level block, inside a table cell, or in the
/// page header / footer).
class ParaRef implements Comparable<ParaRef> {
  const ParaRef(this.block, [this.cell, this.area = 'body']);

  const ParaRef.header(this.block)
      : cell = null,
        area = 'header';

  const ParaRef.footer(this.block)
      : cell = null,
        area = 'footer';

  final int block;
  final List<int>? cell; // [row, col, paragraph]
  final String area; // body, header, footer

  bool get isBody => area == 'body';

  Map<String, Object?> toJson() => {'block': block, if (cell != null) 'cell': cell, if (!isBody) 'area': area};

  static ParaRef fromJson(Map<String, dynamic> j) =>
      ParaRef(j['block'] as int, (j['cell'] as List?)?.cast<int>(), j['area'] as String? ?? 'body');

  String get key => !isBody ? '$area:$block' : (cell == null ? '$block' : '$block:${cell!.join(':')}');

  /// Reading order: header, body, footer.
  @override
  int compareTo(ParaRef other) {
    const areas = ['header', 'body', 'footer'];
    var c = areas.indexOf(area).compareTo(areas.indexOf(other.area));
    if (c == 0) c = block.compareTo(other.block);
    final a = cell, b = other.cell;
    for (var i = 0; c == 0 && a != null && b != null && i < 3; i++) {
      c = a[i].compareTo(b[i]);
    }
    return c;
  }

  @override
  bool operator ==(Object other) => other is ParaRef && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

const _textColors = <Color?>[
  null, Color(0xFF000000), Color(0xFF7F7F7F), Color(0xFFC00000), Color(0xFFE36C09),
  Color(0xFF9C6500), Color(0xFF00843D), Color(0xFF1F5FBF), Color(0xFF6A3FA0),
];
const _highlights = <Color?>[
  null, Color(0xFFFFFF00), Color(0xFF00FF7F), Color(0xFF7FDBFF), Color(0xFFFFB6C1), Color(0xFFFFD27F),
];

String hexOf(Color c) {
  final v = c.toARGB32() & 0xFFFFFF;
  return '#${v.toRadixString(16).padLeft(6, '0')}';
}

class WriterPage extends StatefulWidget {
  const WriterPage({super.key, required this.doc, this.onNewDocument});

  final OpenDoc doc;

  /// Called with the handle of a document created here (envelope, index
  /// cards, labels) so the shell can open it in a new tab.
  final void Function(int handle)? onNewDocument;

  @override
  State<WriterPage> createState() => WriterPageState();
}

class WriterPageState extends State<WriterPage> {
  List<dynamic> _blocks = [];
  List<dynamic> _header = [];
  List<dynamic> _footer = [];
  Map<String, dynamic> _page = {};
  Map<String, dynamic> _stats = {};

  /// Fonts and colours of the page styles, and which page uses which.
  PageLooks _looks = PageLooks.empty;
  final Map<String, ParaController> _controllers = {};
  final Map<String, FocusNode> _focus = {};
  ParaRef _current = const ParaRef(0);

  /// The selection when it spans paragraphs (and any selection while the
  /// mouse is dragging). Otherwise the selection of the current paragraph's
  /// field counts; see [_selected].
  final ValueNotifier<DocRange?> range = ValueNotifier(null);

  /// Above zero while the page itself changes the fields' selections.
  int _syncing = 0;

  /// The column (global x) that Up and Down keep, valid for [_goalAt].
  double _goalX = 0;
  DocPos? _goalAt;

  /// The word or paragraph (or just the place) a mouse selection began with.
  DocRange? _dragFrom;
  int _clicks = 0;
  Duration _clickTime = Duration.zero;
  Offset _clickPoint = Offset.zero;
  Offset _dragPoint = Offset.zero;
  bool _dragging = false;
  Timer? _dragScroll;
  ParaRef? _lastHit;
  final _viewportKey = GlobalKey();
  double _zoom = 1.0;
  bool _showFind = false;
  bool _showChat = false;
  final _findText = TextEditingController();
  final _replaceText = TextEditingController();
  bool _matchCase = false;
  List<dynamic> _hits = [];
  int _hitIndex = -1;
  final _scroll = ScrollController();
  final _findTranslit = TransliterationFormatter();
  final _replaceTranslit = TransliterationFormatter();

  /// The picture, diagram or drawing block that is selected, if any.
  int? _frame;
  final _frameFocus = FocusNode(debugLabel: 'frame');

  /// Size change while a frame's resize handle is dragged (points).
  Offset _resize = Offset.zero;
  final Map<int, ShapeEditorController> _canvases = {};

  int get _doc => widget.doc.handle;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  bool _shown = false;
  bool _caretPlaced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Tabs (an IndexedStack) keep hidden documents alive but invisible and
    // unfocusable; when this document becomes the visible tab, give it the
    // caret back.
    final shown = Visibility.of(context);
    if (shown && !_shown) _restoreCaret();
    _shown = shown;
  }

  /// Like any word processor, a newly shown document has a blinking caret
  /// at its start, and returning to a document puts the caret back where it
  /// was. Phones and tablets wait for a tap (the caret would pop up the
  /// on-screen keyboard).
  void _restoreCaret() {
    if (Platform.isAndroid || Platform.isIOS) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _frame != null || !Visibility.of(context)) return;
      final f = _focus[_current.key];
      if (_caretPlaced && f != null && f.context != null) {
        if (!f.hasFocus) f.requestFocus();
        return;
      }
      final order = _bodyOrder();
      if (order.isEmpty) return;
      _caretPlaced = true;
      _focusPara(order.first, 0);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _dragScroll?.cancel();
    for (final c in _controllers.values) {
      c.dispose();
    }
    for (final f in _focus.values) {
      f.dispose();
    }
    _findText.dispose();
    _replaceText.dispose();
    _scroll.dispose();
    range.dispose();
    _frameFocus.dispose();
    for (final c in _canvases.values) {
      c.dispose();
    }
    CoreImages.instance.forget(_doc);
    super.dispose();
  }

  // ---- core access ------------------------------------------------------------

  dynamic _call(String op, [Map<String, Object?> args = const {}]) {
    try {
      return core({'op': op, 'doc': _doc, ...args});
    } on CoreError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return null;
    }
  }

  /// Reloads the whole document from the core (after structural changes).
  /// The selection across paragraphs is dropped unless [keepRange] says that
  /// the paragraphs are still the same.
  void _reload({ParaRef? focus, int? offset, bool keepRange = false}) {
    final got = _call('writer.get') as Map<String, dynamic>?;
    if (got == null) return;
    if (!keepRange) _dropRange();
    _syncing++;
    setState(() {
      _blocks = got['blocks'] as List<dynamic>;
      _header = got['header'] as List<dynamic>? ?? [];
      _footer = got['footer'] as List<dynamic>? ?? [];
      _page = got['page'] as Map<String, dynamic>;
      _stats = got['stats'] as Map<String, dynamic>;
      _looks = PageLooks.fromJson(got);
      final live = <String>{};
      void sync(ParaRef ref, Map<String, dynamic> para) {
        live.add(ref.key);
        final c = _controllers.putIfAbsent(ref.key, () {
          final c = ParaController(ref);
          return c..addListener(() => _onFieldChanged(c));
        });
        c.ref = ref;
        c.setParagraph(para);
        _focus.putIfAbsent(ref.key, () => FocusNode(debugLabel: 'para ${ref.key}'));
      }

      for (var i = 0; i < _header.length; i++) {
        sync(ParaRef.header(i), _header[i] as Map<String, dynamic>);
      }
      for (var i = 0; i < _footer.length; i++) {
        sync(ParaRef.footer(i), _footer[i] as Map<String, dynamic>);
      }
      for (var b = 0; b < _blocks.length; b++) {
        final block = _blocks[b] as Map<String, dynamic>;
        if (block['type'] == 'paragraph') {
          sync(ParaRef(b), block);
        } else if (block['type'] == 'table') {
          final rows = block['rows'] as List<dynamic>;
          for (var r = 0; r < rows.length; r++) {
            final cells = rows[r] as List<dynamic>;
            for (var c = 0; c < cells.length; c++) {
              final paras = cells[c] as List<dynamic>;
              for (var p = 0; p < paras.length; p++) {
                sync(ParaRef(b, [r, c, p]), paras[p] as Map<String, dynamic>);
              }
            }
          }
        }
      }
      if (_frame != null && (_frame! >= _blocks.length || !_isFrame(_blocks[_frame!] as Map<String, dynamic>))) _frame = null;
      for (final b in _canvases.keys.toList()) {
        if (b >= _blocks.length || (_blocks[b] as Map<String, dynamic>)['type'] != 'drawing') _canvases.remove(b)?.dispose();
      }
      for (final key in _controllers.keys.toList()) {
        if (!live.contains(key)) {
          final c = _controllers.remove(key);
          final f = _focus.remove(key);
          // Dispose after this frame: widgets may still reference them.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            c?.dispose();
            f?.dispose();
          });
        }
      }
    });
    _syncing--;
    widget.doc.refresh();
    if (focus != null) _focusPara(focus, offset ?? 0);
  }

  /// Refreshes one paragraph's runs after typing (cheap).
  void _refreshPara(ParaRef ref) {
    final para = _call('writer.para', {'para': ref.toJson()}) as Map<String, dynamic>?;
    if (para != null) {
      _controllers[ref.key]?.setRuns(para);
      _updateBlockJson(ref, para);
    }
    final stats = _call('writer.stats') as Map<String, dynamic>?;
    if (stats != null) setState(() => _stats = stats);
    widget.doc.refresh();
  }

  void _updateBlockJson(ParaRef ref, Map<String, dynamic> para) {
    if (!ref.isBody) {
      final area = ref.area == 'header' ? _header : _footer;
      if (ref.block < area.length) area[ref.block] = para;
      return;
    }
    if (ref.block >= _blocks.length) return;
    if (ref.cell == null) {
      _blocks[ref.block] = {...para, 'type': 'paragraph'};
    } else {
      final rows = (_blocks[ref.block] as Map<String, dynamic>)['rows'] as List<dynamic>;
      final cell = (rows[ref.cell![0]] as List<dynamic>)[ref.cell![1]] as List<dynamic>;
      cell[ref.cell![2]] = para;
    }
  }

  Map<String, dynamic>? _paraJson(ParaRef ref) {
    if (!ref.isBody) {
      final area = ref.area == 'header' ? _header : _footer;
      return ref.block < area.length ? area[ref.block] as Map<String, dynamic> : null;
    }
    if (ref.block >= _blocks.length) return null;
    final block = _blocks[ref.block] as Map<String, dynamic>;
    if (ref.cell == null) return block['type'] == 'paragraph' ? block : null;
    try {
      final rows = block['rows'] as List<dynamic>;
      return ((rows[ref.cell![0]] as List<dynamic>)[ref.cell![1]] as List<dynamic>)[ref.cell![2]]
          as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Puts the caret in a paragraph once the next frame has shown it.
  void _focusPara(ParaRef ref, int offset) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _moveCaret(DocPos(ref, offset));
    });
    // Run the callback promptly even when nothing else is drawing.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // ---- editing callbacks (from ParaField) --------------------------------------------

  void onTextChanged(ParaRef ref, String text) {
    _call('writer.set_text', {'para': ref.toJson(), 'text': text});
    _refreshPara(ref);
  }

  void onSplit(ParaRef ref, int start, int end) {
    if (range.value != null) {
      _replaceSelection('\n');
      return;
    }
    if (end > start) {
      _call('writer.replace', {'para': ref.toJson(), 'start': start, 'end': end, 'text': ''});
    }
    final next = _call('writer.split', {'para': ref.toJson(), 'at': start});
    if (next is Map<String, dynamic>) {
      _reload(focus: ParaRef.fromJson(next), offset: 0);
    }
  }

  void onBackspaceAtStart(ParaRef ref) {
    final para = _paraJson(ref);
    final kind = para?['kind'] as String? ?? 'normal';
    if (kind == 'bullet' || kind == 'numbered' || kind == 'quote' || kind == 'code') {
      // First backspace turns a list item / quote back into body text.
      _call('writer.kind', {'para': ref.toJson(), 'kind': {'kind': 'normal'}});
      _reload(focus: ref, offset: 0);
      return;
    }
    final merged = _call('writer.merge', {'para': ref.toJson()});
    if (merged is Map<String, dynamic>) {
      _reload(focus: ParaRef.fromJson(merged['para'] as Map<String, dynamic>), offset: merged['at'] as int);
    }
  }

  void onIndent(ParaRef ref, int delta) {
    if (range.value != null) {
      _format({'delta': delta});
      return;
    }
    final kind = _paraJson(ref)?['kind'] as String? ?? 'normal';
    if (kind == 'bullet' || kind == 'numbered') {
      final sel = _controllers[ref.key]?.selection.baseOffset ?? 0;
      _call('writer.indent', {'para': ref.toJson(), 'delta': delta});
      _reload(focus: ref, offset: sel);
    } else if (ref.cell != null) {
      _moveToCell(ref, delta);
    } else if (delta > 0) {
      final c = _controllers[ref.key]!;
      final sel = c.selection;
      final start = sel.start < 0 ? c.text.length : sel.start, end = sel.end < 0 ? c.text.length : sel.end;
      _call('writer.replace', {'para': ref.toJson(), 'start': start, 'end': end, 'text': '\t'});
      _reload(focus: ref, offset: start + 1);
    }
  }

  /// Toolbar indent buttons: list level for list items, left indent for
  /// other paragraphs (Tab in body text still types a tab).
  void _indentButton(int delta) => _format({'delta': delta});

  void _moveToCell(ParaRef ref, int delta) {
    final block = _blocks[ref.block] as Map<String, dynamic>;
    final rows = block['rows'] as List<dynamic>;
    final cols = (rows.first as List<dynamic>).length;
    var index = ref.cell![0] * cols + ref.cell![1] + delta;
    if (index < 0) return;
    if (index >= rows.length * cols) {
      // Tab in the last cell appends a row, like OpenOffice.
      _call('writer.table', {'block': ref.block, 'rows': true, 'at': rows.length, 'count': 1});
      _reload(focus: ParaRef(ref.block, [rows.length, 0, 0]));
      return;
    }
    _focusPara(ParaRef(ref.block, [index ~/ cols, index % cols, 0]), 0);
  }

  // ---- caret and selection ---------------------------------------------------------

  /// The text field state of a paragraph (null if it is not on screen).
  EditableTextState? editableOf(ParaRef ref) =>
      _focus[ref.key]?.context?.findAncestorStateOfType<EditableTextState>();

  /// The laid-out text of a paragraph.
  RenderEditable? _boxOf(ParaRef ref) {
    final box = editableOf(ref)?.renderEditable;
    return box != null && box.attached && box.hasSize ? box : null;
  }

  String _textOf(ParaRef ref) => _controllers[ref.key]?.text ?? '';

  /// Paragraphs of the body and of its tables, in reading order (no header
  /// or footer).
  List<ParaRef> _bodyOrder() => _orderIn('body');

  List<ParaRef> _orderIn(String area) => _paragraphOrder().where((r) => r.area == area).toList();

  /// The selection, or the caret as a collapsed one.
  DocRange _selected() {
    final r = range.value;
    if (r != null) return r;
    final length = _textOf(_current).length;
    final s = _controllers[_current.key]?.selection;
    if (s == null || !s.isValid) {
      final end = DocPos(_current, length);
      return DocRange(end, end);
    }
    return DocRange(
      DocPos(_current, s.baseOffset.clamp(0, length)),
      DocPos(_current, s.extentOffset.clamp(0, length), s.affinity),
    );
  }

  /// The part of a paragraph to paint as selected, and whether the selection
  /// goes on after the paragraph.
  (int, int, bool)? selectedPart(ParaRef ref, int length) {
    if (range.value == null && ref != _current) return null;
    return _selected().partOf(ref, length);
  }

  /// The paragraphs [sel] touches, with the selected part of each.
  Iterable<(ParaController, int, int)> _selectedParts(DocRange sel) sync* {
    for (final ref in _paragraphOrder()) {
      final c = _controllers[ref.key];
      final part = c == null ? null : sel.partOf(ref, c.text.length);
      if (part != null) yield (c!, part.$1, part.$2);
    }
  }

  void _dropRange() {
    _dragFrom = null;
    _dragScroll?.cancel();
    range.value = null;
  }

  /// Forgets a selection across paragraphs (the caret stays).
  void clearRange() {
    if (range.value != null) _dropRange();
  }

  /// A field's selection that changed on its own (a tap, the on-screen
  /// keyboard) replaces the selection across paragraphs.
  void _onFieldChanged(ParaController c) {
    final now = c.selection, seen = c.seen;
    c.seen = now;
    if (_syncing == 0 && (now.baseOffset != seen.baseOffset || now.extentOffset != seen.extentOffset)) clearRange();
  }

  void _moveCaret(DocPos to) => _select(DocRange(to, to));

  /// Selects [sel] and focuses the paragraph where it ends. That paragraph's
  /// field holds the selection itself when it is all in there, and just a
  /// caret otherwise. Select All leaves the focus (and the view) alone.
  void _select(DocRange sel, {bool reveal = true}) {
    var ref = sel.extent.para;
    if (sel.all && _controllers.containsKey(_current.key)) ref = _current;
    final c = _controllers[ref.key], f = _focus[ref.key];
    if (c == null || f == null) return;
    int clamp(int offset) => offset.clamp(0, c.text.length);
    final inOne = !sel.all && sel.anchor.para == sel.extent.para;
    _syncing++;
    if (inOne) {
      c.selection = TextSelection(
        baseOffset: clamp(sel.anchor.offset),
        extentOffset: clamp(sel.extent.offset),
        affinity: sel.extent.affinity,
      );
    } else {
      final at = ref == sel.extent.para ? sel.extent.offset : c.selection.extentOffset;
      c.selection = TextSelection.collapsed(offset: clamp(at), affinity: sel.extent.affinity);
    }
    _syncing--;
    range.value = inOne ? null : sel;
    _setCurrent(ref);
    if (!f.hasFocus) f.requestFocus();
    if (reveal && !sel.all && _boxOf(ref) != null) editableOf(ref)!.bringIntoView(c.selection.extent);
  }

  /// Moves the caret to [to], or with [extend] the end of the selection.
  bool _moveTo(DocPos to, {required bool extend}) {
    _select(DocRange(extend ? _selected().anchor : to, to));
    return true;
  }

  /// The paragraph before or after [ref]; with [inArea], not from the body
  /// into the header or footer (a selection cannot cross there).
  ParaRef? _neighbour(ParaRef ref, bool forward, {required bool inArea}) {
    final order = inArea ? _orderIn(ref.area) : _paragraphOrder();
    final i = order.indexOf(ref);
    final j = forward ? i + 1 : i - 1;
    return i < 0 || j < 0 || j >= order.length ? null : order[j];
  }

  /// Left / Right. Like the other moves, returns false to let the text
  /// field do it when the move stays inside one paragraph.
  bool moveByCharacter(bool forward, {required bool extend}) {
    final sel = _selected();
    if (!extend && !sel.isCollapsed) {
      return range.value != null && _moveTo(forward ? sel.end : sel.start, extend: false);
    }
    return _step(sel.extent, forward, extend, (text, at) {
      final chars = CharacterRange.at(text, at);
      if (forward) {
        chars.moveNext();
        return chars.stringBeforeLength + chars.current.length;
      }
      chars.moveBack();
      return chars.stringBeforeLength;
    });
  }

  /// Ctrl+Left / Ctrl+Right (Option on Apple systems).
  bool moveByWord(bool forward, {required bool extend}) {
    final from = _selected().extent;
    return _step(from, forward, extend, (text, at) {
      final words = _boxOf(from.para)?.wordBoundaries.moveByWordBoundary;
      return forward
          ? words?.getTrailingTextBoundaryAt(at) ?? text.length
          : words?.getLeadingTextBoundaryAt(at - 1) ?? 0;
    });
  }

  bool _step(DocPos from, bool forward, bool extend, int Function(String text, int at) within) {
    final text = _textOf(from.para);
    if (forward ? from.offset >= text.length : from.offset <= 0) {
      final next = _neighbour(from.para, forward, inArea: extend);
      if (next != null) return _moveTo(DocPos(next, forward ? 0 : _textOf(next).length), extend: extend);
      return range.value != null && _moveTo(from, extend: extend);
    }
    if (range.value == null) return false;
    return _moveTo(DocPos(from.para, within(text, from.offset)), extend: extend);
  }

  /// Home / End.
  bool moveToLineEdge(bool forward, {required bool extend}) {
    if (range.value == null) return false;
    final from = _selected().extent;
    final line = _boxOf(from.para)?.getLineAtOffset(from.position);
    if (line == null || !line.isValid) return _moveTo(from, extend: extend);
    final to = forward
        ? DocPos(from.para, line.extentOffset, TextAffinity.upstream)
        : DocPos(from.para, line.baseOffset);
    return _moveTo(to, extend: extend);
  }

  double _caretX(RenderEditable box, TextPosition p) => box.localToGlobal(box.getLocalRectForCaret(p).center).dx;

  /// The position on the line of [p] that is nearest to the global [x].
  DocPos _onLineOf(ParaRef ref, RenderEditable box, TextPosition p, double x) {
    final y = box.localToGlobal(box.getLocalRectForCaret(p).center).dy;
    return DocPos.at(ref, box.getPositionForPoint(Offset(x, y)));
  }

  /// Up / Down: the next line, in this or the neighbouring paragraph, at
  /// the same horizontal position even after shorter lines, as in Word.
  bool moveByLine(bool forward, {required bool extend}) {
    final sel = _selected();
    final from = extend ? sel.extent : (forward ? sel.end : sel.start);
    final box = _boxOf(from.para);
    if (box == null) return true;
    final x = from == _goalAt ? _goalX : _caretX(box, from.position);
    DocPos? to;
    final lines = box.startVerticalCaretMovement(from.position);
    if (forward ? lines.moveNext() : lines.movePrevious()) {
      to = _onLineOf(from.para, box, lines.current, x);
    } else {
      final next = _lineNeighbour(from.para, forward, x, inArea: extend);
      if (next != null) {
        final edge = TextPosition(offset: forward ? 0 : _textOf(next).length);
        final nextBox = _boxOf(next);
        to = nextBox == null ? DocPos.at(next, edge) : _onLineOf(next, nextBox, edge, x);
      }
    }
    // The first or last line: go to its start or end.
    to ??= DocPos(from.para, forward ? _textOf(from.para).length : 0);
    _moveTo(to, extend: extend);
    _goalX = x;
    _goalAt = _selected().extent;
    return true;
  }

  /// The paragraph below or above [ref] on the page. Inside a table that is
  /// the same column of the next row, and entering one, the column at [x].
  ParaRef? _lineNeighbour(ParaRef ref, bool down, double x, {required bool inArea}) {
    List<dynamic> rowsOf(int block) => (_blocks[block] as Map<String, dynamic>)['rows'] as List<dynamic>;
    ParaRef inCell(int block, int row, int col) {
      final paras = (rowsOf(block)[row] as List<dynamic>)[col] as List<dynamic>;
      return ParaRef(block, [row, col, down ? 0 : paras.length - 1]);
    }

    final cell = ref.cell;
    if (cell != null) {
      final rows = rowsOf(ref.block);
      final p = cell[2] + (down ? 1 : -1);
      if (p >= 0 && p < ((rows[cell[0]] as List<dynamic>)[cell[1]] as List<dynamic>).length) {
        return ParaRef(ref.block, [cell[0], cell[1], p]);
      }
      final row = cell[0] + (down ? 1 : -1);
      if (row >= 0 && row < rows.length) return inCell(ref.block, row, cell[1]);
    }
    final order = inArea ? _orderIn(ref.area) : _paragraphOrder();
    var j = order.indexOf(ref);
    if (j < 0) return null;
    do {
      j += down ? 1 : -1;
      if (j < 0 || j >= order.length) return null;
    } while (cell != null && order[j].isBody && order[j].block == ref.block);
    final next = order[j];
    if (next.cell == null) return next;
    var best = next;
    var bestDistance = double.infinity;
    final cols = (rowsOf(next.block)[next.cell![0]] as List<dynamic>).length;
    for (var col = 0; col < cols; col++) {
      final candidate = inCell(next.block, next.cell![0], col);
      final box = _boxOf(candidate);
      if (box == null) continue;
      final left = box.localToGlobal(Offset.zero).dx;
      final distance = (x - x.clamp(left, left + box.size.width)).abs();
      if (distance < bestDistance) {
        bestDistance = distance;
        best = candidate;
      }
    }
    return best;
  }

  /// Page Up / Page Down: scrolls one screen and puts the caret on the text
  /// that is now where the caret was, like Word.
  bool moveByPage(bool forward, {required bool extend}) {
    final from = _selected().extent;
    final box = _boxOf(from.para);
    if (!_scroll.hasClients || box == null) return true;
    final caret = box.localToGlobal(box.getLocalRectForCaret(from.position).center);
    final pos = _scroll.position;
    final step = (pos.viewportDimension - 48).clamp(48.0, double.infinity) * (forward ? 1 : -1);
    final to = (pos.pixels + step).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    final moved = to - pos.pixels;
    _scroll.jumpTo(to);
    // What the scroll could not cover (near the ends) moves the caret instead.
    final point = caret.translate(0, step - moved);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _positionAt(point, extend ? from.para.area : 'body');
      if (target != null) _moveTo(target, extend: extend);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return true;
  }

  /// Ctrl+Home / Ctrl+End.
  bool moveToEdge(bool forward, {required bool extend}) {
    final order = extend ? _orderIn(_selected().anchor.para.area) : _bodyOrder();
    if (order.isEmpty) return true;
    final target = forward ? order.last : order.first;
    return _moveTo(DocPos(target, forward ? _textOf(target).length : 0), extend: extend);
  }

  /// Ctrl+Up / Ctrl+Down: start of this or the previous paragraph, or of the
  /// next paragraph.
  bool moveByParagraph(bool forward, {required bool extend}) {
    final from = _selected().extent;
    if (!forward && from.offset > 0) return _moveTo(DocPos(from.para, 0), extend: extend);
    final next = _neighbour(from.para, forward, inArea: extend);
    if (next != null) return _moveTo(DocPos(next, 0), extend: extend);
    return _moveTo(DocPos(from.para, forward ? _textOf(from.para).length : 0), extend: extend);
  }

  /// Ctrl+A: the whole body, or the whole header or footer.
  bool selectAll() {
    final order = _orderIn(_current.area);
    if (order.isEmpty) return false;
    final body = _current.isBody;
    if (order.length == 1 && !(body && _blocks.length > 1)) return false;
    _select(DocRange(DocPos(order.first, 0), DocPos(order.last, _textOf(order.last).length), all: body));
    return true;
  }

  // ---- mouse -----------------------------------------------------------------------

  /// The position in a paragraph nearest to [point] (global).
  DocPos? _positionIn(ParaRef ref, Offset point) {
    final box = _boxOf(ref);
    if (box == null) return null;
    final top = box.localToGlobal(Offset.zero).dy;
    final half = box.preferredLineHeight / 2;
    final lo = top + half;
    final hi = top + box.size.height - half;
    return DocPos.at(ref, box.getPositionForPoint(Offset(point.dx, point.dy.clamp(lo, hi < lo ? lo : hi))));
  }

  /// The text position nearest to [point] (global) in the body, header or
  /// footer: for the margins, gaps and the space below the last line.
  DocPos? _positionAt(Offset point, String area) {
    Rect? rectOf(ParaRef ref) {
      final box = _boxOf(ref);
      return box == null ? null : box.localToGlobal(Offset.zero) & box.size;
    }

    // While dragging, mostly still the same paragraph.
    final last = _lastHit;
    if (last != null && last.area == area && _controllers.containsKey(last.key) && (rectOf(last)?.contains(point) ?? false)) {
      return _positionIn(last, point);
    }
    ParaRef? best;
    var bestDistance = double.infinity;
    for (final ref in _orderIn(area)) {
      final rect = rectOf(ref);
      if (rect == null) continue;
      final dy = (point.dy - point.dy.clamp(rect.top, rect.bottom)).abs();
      final dx = (point.dx - point.dx.clamp(rect.left, rect.right)).abs();
      final d = dy * 1000 + dx; // nearest line first, then nearest column (tables)
      if (d < bestDistance) {
        bestDistance = d;
        best = ref;
      }
    }
    _lastHit = best;
    return best == null ? null : _positionIn(best, point);
  }

  /// Puts the caret in the body text nearest to [point] (global): a tap on
  /// the page outside the text.
  void _placeCaretAt(Offset point) {
    final pos = _positionAt(point, 'body');
    if (pos != null) _moveCaret(pos);
  }

  /// What a press selects at [pos]: nothing but the place, with a double
  /// click its word, with a triple click its paragraph.
  DocRange _unitAt(DocPos pos) {
    if (_clicks == 2) {
      final word = _boxOf(pos.para)?.getWordBoundary(pos.position);
      if (word != null && word.isValid) return DocRange(DocPos(pos.para, word.start), DocPos(pos.para, word.end));
    }
    if (_clicks == 3) return DocRange(DocPos(pos.para, 0), DocPos(pos.para, _textOf(pos.para).length));
    return DocRange(pos, pos);
  }

  /// A mouse button went down on paragraph [ref], or on the empty page.
  void onMouseDown(PointerDownEvent event, ParaRef? ref) {
    final point = event.position;
    if (event.buttons == kSecondaryButton) {
      // Only claimed on the selection, which it keeps.
      showRangeMenu(point);
      return;
    }
    final pos = ref == null ? _positionAt(point, 'body') : _positionIn(ref, point);
    if (pos == null) return;
    final again = event.timeStamp - _clickTime < const Duration(milliseconds: 500) && (point - _clickPoint).distance < 8;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    _clicks = again && !shift ? _clicks % 3 + 1 : 1;
    _clickTime = event.timeStamp;
    _clickPoint = point;
    _dragPoint = point;
    _dragging = false;
    final anchor = _selected().anchor;
    if (shift && anchor.para.area == pos.para.area) {
      _select(DocRange(anchor, pos), reveal: false);
      _dragFrom = DocRange(anchor, anchor);
    } else {
      final unit = _unitAt(pos);
      _select(unit, reveal: false);
      _dragFrom = unit;
    }
    // Reopens the input connection if it was closed while focused.
    editableOf(pos.para)?.requestKeyboard();
  }

  void onMouseMove(Offset point) {
    if (_dragFrom == null) return;
    _dragPoint = point;
    if (!_dragging && (point - _clickPoint).distance < 2) return;
    _dragging = true;
    _extendDrag();
    if (_dragOvershoot() == 0) {
      _dragScroll?.cancel();
      _dragScroll = null;
    } else if (!(_dragScroll?.isActive ?? false)) {
      _dragScroll = Timer.periodic(const Duration(milliseconds: 16), (_) => _scrollDrag());
    }
  }

  /// How far the pointer is above (negative) or below the pages' view.
  double _dragOvershoot() {
    final view = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (view == null || !view.hasSize) return 0;
    final top = view.localToGlobal(Offset.zero).dy + 8;
    final bottom = top + view.size.height - 16;
    return bottom < top ? 0 : _dragPoint.dy - _dragPoint.dy.clamp(top, bottom);
  }

  void _scrollDrag() {
    final over = _dragOvershoot();
    if (!mounted || _dragFrom == null || over == 0 || !_scroll.hasClients) {
      _dragScroll?.cancel();
      _dragScroll = null;
      return;
    }
    final pos = _scroll.position;
    final to = (pos.pixels + (over * 0.4).clamp(-40.0, 40.0)).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (to == pos.pixels) return;
    _scroll.jumpTo(to);
    _extendDrag();
  }

  /// Extends the selection to the pointer, by whole words or paragraphs
  /// after a double or triple click. The focus follows on release.
  void _extendDrag() {
    final from = _dragFrom;
    if (from == null) return;
    final pos = _positionAt(_dragPoint, from.start.para.area);
    if (pos == null) return;
    final unit = _unitAt(pos);
    if (unit.start.compareTo(from.start) < 0) {
      range.value = DocRange(from.end, unit.start);
    } else {
      range.value = DocRange(from.start, unit.end.compareTo(from.end) > 0 ? unit.end : from.end);
    }
  }

  void onMouseUp() {
    _dragScroll?.cancel();
    _dragScroll = null;
    final sel = range.value;
    if (mounted && _dragFrom != null && _dragging && sel != null) _select(sel, reveal: false);
    _dragFrom = null;
    _dragging = false;
  }

  /// Whether a right click at [point] is on a selection across paragraphs.
  /// Elsewhere it ends that selection, and the text field handles it.
  bool claimsRightClick(Offset point) {
    final sel = range.value;
    if (sel == null) return false;
    final pos = _positionAt(point, sel.start.para.area);
    if (pos != null && pos.compareTo(sel.start) >= 0 && pos.compareTo(sel.end) <= 0) return true;
    clearRange();
    return false;
  }

  /// Context menu of a selection across paragraphs.
  Future<void> showRangeMenu(Offset point) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(point.dx, point.dy, point.dx, point.dy),
      items: [
        PopupMenuItem(value: 'cut', child: Text(t('Cut'))),
        PopupMenuItem(value: 'copy', child: Text(t('Copy'))),
        PopupMenuItem(value: 'paste', child: Text(t('Paste'))),
        PopupMenuItem(value: 'convert', child: Text(t('Convert text…'))),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'cut' || 'copy':
        copySelection(cut: action == 'cut');
      case 'paste':
        await paste();
      case 'convert':
        await showConvertMenu(point);
    }
  }

  // ---- editing the selection -------------------------------------------------------

  /// Replaces [sel] in the core only; returns the end of the new text.
  DocPos? _replaceInCore(DocRange sel, String text, {String op = 'writer.replace_range'}) {
    final end = _call(op, {
      'from': sel.start.toJson(),
      'to': sel.end.toJson(),
      'text': text,
      if (sel.all) 'all': true,
    });
    if (end is! Map<String, dynamic>) return null;
    return DocPos(ParaRef.fromJson(end['para'] as Map<String, dynamic>), end['at'] as int);
  }

  /// Replaces the selection; line breaks in [text] start new paragraphs.
  bool _replaceSelection(String text, {String op = 'writer.replace_range'}) {
    final end = _replaceInCore(_selected(), text, op: op);
    if (end == null) return false;
    _reload(focus: end.para, offset: end.offset);
    return true;
  }

  /// Deletes the selection across paragraphs because something is typed in
  /// [c], the focused field, and returns the field's new value. The field
  /// moves to the paragraph that remains, so that it keeps the focus and an
  /// input method can go on composing.
  TextEditingValue? typeOver(ParaController c) {
    final sel = range.value;
    final old = c.ref;
    final editable = editableOf(old);
    final end = sel == null ? null : _replaceInCore(sel, '');
    if (end == null) return null;
    // The input method must not see the field without what was just typed.
    editable?.beginBatchEdit();
    scheduleMicrotask(() => editable?.endBatchEdit());
    if (end.para != old) {
      final f = _focus.remove(old.key)!;
      _controllers.remove(old.key);
      final otherC = _controllers.remove(end.para.key);
      final otherF = _focus.remove(end.para.key);
      _controllers[end.para.key] = c;
      _focus[end.para.key] = f;
      if (otherC != null && otherF != null) {
        _controllers[old.key] = otherC;
        _focus[old.key] = otherF;
      }
    }
    _current = end.para;
    _reload();
    _syncing++;
    c.value = TextEditingValue(
      text: c.text,
      selection: TextSelection.collapsed(offset: end.offset.clamp(0, c.text.length)),
    );
    _syncing--;
    return c.value;
  }

  /// Backspace and Delete: the selection across paragraphs, or at the edge
  /// of a paragraph its join with the neighbour.
  bool onDelete(bool forward) {
    if (range.value != null) {
      _replaceSelection('');
      return true;
    }
    final sel = _selected();
    if (!sel.isCollapsed) return false;
    final at = sel.extent;
    if (!forward && at.offset == 0) {
      onBackspaceAtStart(at.para);
      return true;
    }
    if (!forward || at.offset < _textOf(at.para).length) return false;
    final cell = at.para.cell;
    final next = cell != null
        ? ParaRef(at.para.block, [cell[0], cell[1], cell[2] + 1])
        : ParaRef(at.para.block + 1, null, at.para.area);
    if (next.isBody && cell == null && next.block < _blocks.length) {
      if ((_blocks[next.block] as Map<String, dynamic>)['type'] == 'page_break') {
        _call('writer.remove_block', {'at': next.block});
        _reload(focus: at.para, offset: at.offset);
        return true;
      }
    }
    if (_paraJson(next) != null) {
      _replaceInCore(DocRange(at, DocPos(next, 0)), '');
      _call('writer.break_undo');
      _reload(focus: at.para, offset: at.offset);
    }
    return true;
  }

  /// Copies or cuts the selection (false: there is none). The system
  /// clipboard gets its text; the core keeps it with its formatting.
  bool copySelection({bool cut = false}) {
    final sel = _selected();
    if (sel.isCollapsed) return false;
    final text = _call('writer.copy', {
      'from': sel.start.toJson(),
      'to': sel.end.toJson(),
      if (sel.all) 'all': true,
    });
    if (text is! String) return true;
    Clipboard.setData(ClipboardData(text: text));
    if (cut && _replaceSelection('')) _call('writer.break_undo');
    return true;
  }

  /// Pastes over the selection: with its formatting what was copied in
  /// Akshara (unless [plain]), and text from elsewhere with its lines as
  /// paragraphs.
  Future<void> paste({bool plain = false}) async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || !mounted) return;
    if (_replaceSelection(text, op: plain ? 'writer.replace_range' : 'writer.paste')) _call('writer.break_undo');
  }

  List<ParaRef> _paragraphOrder() {
    final out = <ParaRef>[for (var i = 0; i < _header.length; i++) ParaRef.header(i)];
    for (var b = 0; b < _blocks.length; b++) {
      final block = _blocks[b] as Map<String, dynamic>;
      if (block['type'] == 'paragraph') {
        out.add(ParaRef(b));
      } else if (block['type'] == 'table') {
        final rows = block['rows'] as List<dynamic>;
        for (var r = 0; r < rows.length; r++) {
          final cells = rows[r] as List<dynamic>;
          for (var c = 0; c < cells.length; c++) {
            for (var p = 0; p < (cells[c] as List<dynamic>).length; p++) {
              out.add(ParaRef(b, [r, c, p]));
            }
          }
        }
      }
    }
    out.addAll([for (var i = 0; i < _footer.length; i++) ParaRef.footer(i)]);
    return out;
  }

  /// A paragraph got the focus (when the page did not give it: a tap).
  void onFocused(ParaRef ref) {
    if (_current != ref) clearRange();
    _setCurrent(ref);
  }

  void _setCurrent(ParaRef ref) {
    if (_current != ref || _frame != null) {
      _call('writer.break_undo');
      setState(() {
        _current = ref;
        _frame = null;
      });
    }
  }

  // ---- pictures, diagrams and drawings -----------------------------------------------

  static bool _isFrame(Map<String, dynamic> block) => const {'image', 'diagram', 'drawing'}.contains(block['type']);

  int get _insertAt => _current.isBody ? _current.block + 1 : _blocks.length;

  void _selectFrame(int b) {
    if (_frame == b) return;
    _call('writer.break_undo');
    clearRange();
    setState(() => _frame = b);
    if (!_frameFocus.hasFocus) _frameFocus.requestFocus();
  }

  /// Types dictated text at the caret (replacing a selection), with a
  /// separating space when the caret follows a word.
  void _insertDictation(String text) {
    final start = _selected().start;
    final c = _controllers[start.para.key];
    if (c == null) return;
    final before = c.text.substring(0, start.offset);
    if (_replaceSelection(before.isEmpty || RegExp(r'\s$').hasMatch(before) ? text : ' $text')) {
      _call('writer.break_undo');
    }
  }

  /// Inserts a chat answer (Markdown) after the current paragraph.
  void _insertAnswer(String text, {required bool plain}) {
    final at = _insertAt;
    _call('writer.insert_markdown', {'at': at, 'text': text, 'plain': plain});
    _reload(focus: ParaRef(at));
  }

  Future<void> _insertPicture() async {
    final path = await showPictureDialog(context);
    if (path == null) return;
    final at = _insertAt;
    if (_call('writer.insert_image', {'at': at, 'path': path}) != null || mounted) {
      _reload();
      _selectFrame(at);
    }
  }

  Future<void> _insertDiagram() async {
    final source = await showMermaidDialog(context);
    if (source == null) return;
    final at = _insertAt;
    _call('writer.insert_diagram', {'at': at, 'source': source});
    _reload();
    _selectFrame(at);
  }

  void _insertDrawing() {
    final at = _insertAt;
    _call('writer.insert_drawing', {'at': at});
    _reload();
    _selectFrame(at);
  }

  Future<void> _editFrame(int b) async {
    final block = _blocks[b] as Map<String, dynamic>;
    switch (block['type']) {
      case 'diagram':
        final source = await showMermaidDialog(context, initial: block['source'] as String? ?? '');
        if (source == null) return;
        _call('writer.frame', {'block': b, 'source': source});
      case 'image':
        final text = await askText(context, t('Alternative text'), initial: block['description'] as String? ?? '', label: t('Describe the picture for people who cannot see it'));
        if (text == null) return;
        _call('writer.frame', {'block': b, 'description': text});
      default:
        return;
    }
    _reload();
  }

  void _removeFrame(int b) {
    _call('writer.remove_block', {'at': b});
    _frame = null;
    _reload(focus: ParaRef(b.clamp(0, _blocks.length - 1)));
  }

  ShapeEditorController _canvas(int b) => _canvases.putIfAbsent(
        b,
        () => ShapeEditorController(doc: _doc, onChanged: _reload, onError: (m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m))))
          ..target = {'block': b}
          ..editDiagram = (source) => showMermaidDialog(context, initial: source),
      );

  /// Size of a frame block in points, with the resize preview applied.
  Size _frameSize(int b, Map<String, dynamic> block) {
    var w = ((block['width'] as num?) ?? 100).toDouble();
    var h = ((block['height'] as num?) ?? 100).toDouble();
    if (_frame == b && _resize != Offset.zero) {
      final nw = (w + _resize.dx).clamp(8.0, 14400.0);
      h = block['type'] == 'drawing' ? (h + _resize.dy).clamp(8.0, 14400.0) : h * nw / w;
      w = nw;
    }
    return Size(w, h);
  }

  Widget _frameBlock(int b, Map<String, dynamic> block, ThemeData theme) {
    final selected = _frame == b;
    final size = _frameSize(b, block);
    final w = size.width * _scale, h = size.height * _scale;
    final Widget content = switch (block['type']) {
      'image' => CoreImage(doc: _doc, id: block['image'] as String, width: w, height: h),
      'diagram' => Container(color: Colors.white, child: FigureView(figure: block['figure'] as Map<String, dynamic>, width: w, height: h)),
      _ => DecoratedBox(
          decoration: BoxDecoration(border: Border.all(color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7))),
          child: ShapeEditor(
            controller: _canvas(b),
            shapes: block['shapes'] as List<dynamic>? ?? const [],
            width: size.width,
            height: size.height,
            scale: _scale,
            background: Colors.white,
          ),
        ),
    };
    final drawing = block['type'] == 'drawing';
    final frame = Listener(
      onPointerDown: (_) => _selectFrame(b),
      child: GestureDetector(
        onDoubleTap: drawing ? null : () => _editFrame(b),
        onSecondaryTapUp: drawing ? null : (d) => _frameMenu(d.globalPosition, b),
        onLongPressStart: drawing ? null : (d) => _frameMenu(d.globalPosition, b),
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: selected ? theme.colorScheme.primary : Colors.transparent, width: 2),
              ),
              child: content,
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder(
                  valueListenable: range,
                  builder: (context, range, _) => range != null && range.coversBlock(b)
                      ? ColoredBox(color: theme.colorScheme.primary.withValues(alpha: 0.4))
                      : const SizedBox.shrink(),
                ),
              ),
            ),
            if (selected)
              Positioned(
                right: -6,
                bottom: -6,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeDownRight,
                  child: GestureDetector(
                    onPanUpdate: (d) => setState(() => _resize += d.delta / _scale),
                    onPanEnd: (_) {
                      final s = _frameSize(b, block);
                      setState(() => _resize = Offset.zero);
                      _call('writer.frame', {'block': b, 'width': s.width, if (drawing) 'height': s.height});
                      _reload();
                    },
                    child: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(color: Colors.white, border: Border.all(color: theme.colorScheme.primary, width: 1.5)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Padding(
      key: ValueKey('frame-$b'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: switch (block['align']) { 'left' || 'justify' => Alignment.centerLeft, 'right' => Alignment.centerRight, _ => Alignment.center },
        child: Focus(
          focusNode: selected ? _frameFocus : null,
          onKeyEvent: (node, e) {
            if (!selected || drawing || e is! KeyDownEvent) return KeyEventResult.ignored;
            if (e.logicalKey == LogicalKeyboardKey.delete || e.logicalKey == LogicalKeyboardKey.backspace) {
              _removeFrame(b);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: frame,
        ),
      ),
    );
  }

  Future<void> _frameMenu(Offset pos, int b) async {
    final type = (_blocks[b] as Map<String, dynamic>)['type'];
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        if (type == 'diagram') PopupMenuItem(value: 'edit', child: Text(t('Edit diagram…'))),
        if (type == 'image') PopupMenuItem(value: 'edit', child: Text(t('Alternative text…'))),
        PopupMenuItem(value: 'left', child: Text(t('Align left'))),
        PopupMenuItem(value: 'center', child: Text(t('Centre'))),
        PopupMenuItem(value: 'right', child: Text(t('Align right'))),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'delete', child: Text(t('Delete'))),
      ],
    );
    switch (action) {
      case 'edit':
        await _editFrame(b);
      case 'left' || 'center' || 'right':
        _call('writer.frame', {'block': b, 'align': action});
        _reload();
      case 'delete':
        _removeFrame(b);
    }
  }

  /// Contextual toolbar of the selected frame.
  Widget _frameBar(ThemeData theme, int b) {
    final block = _blocks[b] as Map<String, dynamic>;
    final type = block['type'];
    final common = <Widget>[
      for (final (a, icon, tip) in [
        ('left', Icons.format_align_left, 'Align left'),
        ('center', Icons.format_align_center, 'Centre'),
        ('right', Icons.format_align_right, 'Align right'),
      ])
        IconButton(
          tooltip: t(tip),
          isSelected: block['align'] == a,
          icon: Icon(icon),
          onPressed: () {
            _call('writer.frame', {'block': b, 'align': a});
            _reload();
          },
        ),
      if (type == 'diagram') TextButton.icon(onPressed: () => _editFrame(b), icon: const Icon(Icons.edit_outlined), label: Text(t('Edit diagram…'))),
      if (type == 'image') TextButton.icon(onPressed: () => _editFrame(b), icon: const Icon(Icons.short_text), label: Text(t('Alternative text…'))),
      IconButton(tooltip: t('Delete'), icon: const Icon(Icons.delete_outline), onPressed: () => _removeFrame(b)),
      IconButton(tooltip: t('Close'), icon: const Icon(Icons.close), onPressed: () => setState(() => _frame = null)),
    ];
    if (type == 'drawing') {
      final c = _canvas(b);
      return ShapeToolbar(
        controller: c,
        onInsertPicture: () async {
          final path = await showPictureDialog(context);
          if (path != null) c.insertPicture(path);
        },
        onInsertDiagram: () async {
          final source = await showMermaidDialog(context);
          if (source != null) c.insertDiagram(source);
        },
        trailing: [const SizedBox(height: 28, child: VerticalDivider(width: 12)), ...common],
      );
    }
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(children: [
          Icon(type == 'image' ? Icons.image_outlined : Icons.account_tree_outlined, size: 20),
          const SizedBox(width: 8),
          Text(type == 'image' ? t('Picture') : t('Diagram')),
          const SizedBox(width: 8),
          ...common,
        ]),
      ),
    );
  }

  void undo() => _history('undo');

  void redo() => _history('redo');

  void _history(String op) {
    final at = _selected().start;
    if (core({'op': op, 'doc': _doc}) == true) {
      _reload();
      // The same place, or the next paragraph if that one is gone.
      final order = _paragraphOrder();
      if (order.isEmpty) return;
      final ref = order.firstWhere((r) => r.compareTo(at.para) >= 0, orElse: () => order.last);
      _focusPara(ref, ref == at.para ? at.offset : 0);
    }
  }

  // ---- formatting ------------------------------------------------------------------

  /// Attributes all of the selected text has.
  Map<String, dynamic> _attrsAtSelection() {
    final sel = range.value;
    if (sel == null) {
      final now = _selected();
      return _controllers[now.start.para.key]?.attrsAt(now.start.offset, now.end.offset) ?? const {};
    }
    Map<String, dynamic>? common;
    for (final (c, start, end) in _selectedParts(sel)) {
      if (end == start) continue;
      final attrs = c.attrsAt(start, end);
      if (common == null) {
        common = attrs;
      } else {
        common.removeWhere((k, v) => attrs[k] != v);
      }
      if (common.isEmpty) break;
    }
    return common ?? const {};
  }

  void toggleAttr(String name) {
    final on = _attrsAtSelection()[name] == true;
    final patch = <String, Object?>{name: !on};
    if (name == 'superscript' && !on) patch['subscript'] = false;
    if (name == 'subscript' && !on) patch['superscript'] = false;
    _format({'patch': patch});
  }

  /// Formats the selected text or paragraphs (see `writer.format_range`) and
  /// leaves them selected.
  void _format(Map<String, Object?> format, [DocRange? selection]) {
    final sel = selection ?? _selected();
    _call('writer.format_range', {'from': sel.start.toJson(), 'to': sel.end.toJson(), ...format});
    _reload(keepRange: true);
    _selectLater(sel);
  }

  /// Selects [sel] once the next frame has shown the changed paragraphs.
  void _selectLater(DocRange sel) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _select(sel, reveal: false);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _setKind(String kind, [int level = 0]) => _format({
        'kind': {'kind': kind, 'level': level},
      });

  void _toggleList(String kind) {
    final current = _paraJson(_selected().start.para)?['kind'];
    _setKind(current == kind ? 'normal' : kind);
  }

  void _setAlign(String align) => _format({'align': align});

  /// The page (0-based, counted by page breaks) a paragraph is on; header
  /// and footer count as the first page, where they are edited.
  int _pageOf(ParaRef ref) {
    if (!ref.isBody) return 0;
    var page = 0;
    for (var b = 0; b < ref.block && b < _blocks.length; b++) {
      if ((_blocks[b] as Map<String, dynamic>)['type'] == 'page_break') page++;
    }
    return page;
  }

  /// Sets the font of the selected text (null: back to automatic).
  void _setFont(String? font) => _format({
        'patch': {'font': font},
      });

  /// Fonts and colours for the selection, whole paragraphs, the page's
  /// style or the whole document.
  Future<void> _fontsDialog() async {
    final sel = _selected();
    final page = _pageOf(sel.start.para);
    final styleIndex = _looks.styleOf(page);
    final style = styleIndex < _looks.names.length ? _looks.names[styleIndex] : null;
    final attrs = _attrsAtSelection();
    final got = _call('writer.page_styles') as Map<String, dynamic>?;
    if (got == null) return;
    final raw = ((got['page_styles'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();
    final own = styleIndex < raw.length ? raw[styleIndex] : const <String, dynamic>{};
    final defaults = (got['defaults'] as Map<String, dynamic>?) ?? const {};
    final text = (attrs['font'] as String?, parseHexColor(attrs['color']));
    final choice = await showFontsDialog(
      context,
      pageStyle: style,
      values: {
        FontScope.selection: text,
        FontScope.paragraphs: text,
        FontScope.pageStyle: (own['font'] as String?, parseHexColor(own['color'])),
        FontScope.document: (defaults['font'] as String?, parseHexColor(defaults['color'])),
      },
    );
    if (choice == null || !mounted) return;
    final color = choice.color == null ? null : hexOfColor(choice.color!);
    switch (choice.scope) {
      case FontScope.selection:
        if (choice.patch.isNotEmpty) _format({'patch': choice.patch}, sel);
      case FontScope.paragraphs:
        if (choice.patch.isEmpty) return;
        final whole = DocRange(DocPos(sel.start.para, 0), DocPos(sel.end.para, _textOf(sel.end.para).length));
        _format({'patch': choice.patch}, whole);
      case FontScope.pageStyle:
        _call('writer.page_style', {...own, 'old': style, 'name': style, 'font': choice.font, 'color': color});
        _reload(keepRange: true);
        _selectLater(sel);
      case FontScope.document:
        _call('writer.defaults', {'font': choice.font, 'color': color});
        _reload(keepRange: true);
        _selectLater(sel);
    }
  }

  /// The page styles dialog for the page with the caret.
  Future<void> _pageStyles() async {
    final at = _current.isBody ? _current.block + 1 : null;
    final outcome = await showPageStylesDialog(context, doc: _doc, page: _pageOf(_current), insertAt: at);
    if (outcome == null || !mounted) return;
    final newPage = outcome.newPageAt;
    _reload(focus: newPage != null ? ParaRef(newPage + 1) : null);
  }

  Future<void> _editLink() async {
    final sel = _selected();
    if (sel.isCollapsed) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Select the text to link first.'))));
      return;
    }
    final current = _attrsAtSelection()['link'] as String? ?? 'https://';
    final url = await askText(context, 'Hyperlink', initial: current, label: t('http(s):// or mailto: address'));
    if (url == null) return;
    _format({
      'patch': {'link': url.trim().isEmpty ? null : url.trim()},
    }, sel);
  }

  void _insertTable() async {
    final spec = await askText(context, 'Insert table', initial: '3 x 3', label: t('Rows x columns'));
    if (spec == null) return;
    final m = RegExp(r'(\d+)\s*[x×*, ]\s*(\d+)').firstMatch(spec);
    if (m == null) return;
    final rows = int.parse(m.group(1)!).clamp(1, 200), cols = int.parse(m.group(2)!).clamp(1, 20);
    final at = _current.block + 1;
    _call('writer.insert_table', {'at': at, 'rows': rows, 'cols': cols});
    _reload(focus: ParaRef(at, const [0, 0, 0]));
  }

  /// Converts the selection (or the whole paragraph) with teltools: into
  /// another Indic script, IAST, or from Roman letters or IAST into a script
  /// (see `writer.transliterate`). Its formatting stays, and it stays
  /// selected.
  void _convertText(String spec) {
    var sel = _selected();
    if (sel.isCollapsed) {
      final ref = sel.extent.para;
      sel = DocRange(DocPos(ref, 0), DocPos(ref, _textOf(ref).length));
    }
    final [mode, script, ...] = spec.split(':');
    final end = _call('writer.transliterate', {
      'from': sel.start.toJson(),
      'to': sel.end.toJson(),
      'mode': mode,
      'script': script,
      'native_digits': TranslitSettings.instance.nativeDigits,
    });
    if (end is! Map<String, dynamic>) return;
    _reload(keepRange: true);
    _selectLater(DocRange(sel.start, DocPos(ParaRef.fromJson(end['para'] as Map<String, dynamic>), end['at'] as int), all: sel.all));
  }

  /// The choices of [_convertText] as a menu at [point] (global).
  Future<void> showConvertMenu(Offset point) async {
    final spec = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(point.dx, point.dy, point.dx, point.dy),
      items: convertMenuItems(),
    );
    if (spec != null && mounted) _convertText(spec);
  }

  void _insertPageBreak() {
    final at = _current.block + 1;
    _call('writer.insert_page_break', {'at': at});
    _reload(focus: ParaRef(at + 1));
  }

  // ---- page: setup, header and footer, templates, printing ----------------------------

  Future<void> _pageSetup() async {
    final choice = await showPageSetupDialog(context, _page);
    if (choice == null) return;
    _call('writer.page', choice.toJson());
    _reload();
  }

  void _toggleArea(String area) {
    final on = (area == 'header' ? _header : _footer).isEmpty;
    _call('writer.$area', {'on': on});
    _reload(focus: on ? (area == 'header' ? const ParaRef.header(0) : const ParaRef.footer(0)) : null);
  }

  void _insertField(String field) {
    final at = _replaceInCore(_selected(), '');
    if (at == null) return;
    _call('writer.field', {'para': at.para.toJson(), 'at': at.offset, 'field': field});
    _reload(focus: at.para, offset: at.offset + 1);
  }

  Future<void> _letterhead() async {
    final args = await showLetterheadDialog(context);
    if (args == null) return;
    _call('writer.letterhead', args);
    _reload();
  }

  Future<void> _newFromWizard(Future<int?> Function(BuildContext) wizard) async {
    try {
      final handle = await wizard(context);
      if (handle == null) return;
      final open = widget.onNewDocument;
      if (open != null) {
        open(handle);
      } else {
        core({'op': 'close', 'doc': handle});
      }
    } on CoreError catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Future<void> _print({bool pdfOnly = false}) async {
    final got = _call('writer.get') as Map<String, dynamic>?;
    if (got == null) return;
    final ids = <String>[];
    for (final b in (got['blocks'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      if (b['type'] == 'image') ids.add(b['image'] as String);
      if (b['type'] == 'drawing') ids.addAll(shapeImageIds(b['shapes'] as List<dynamic>));
    }
    await CoreImages.instance.preload(_doc, ids);
    if (!mounted) return;
    showPrintPreview(context, writerPrintJob(got, title: widget.doc.title, doc: _doc), pdfOnly: pdfOnly);
  }

  void _tableAction(int block, int row, int col, String action) {
    switch (action) {
      case 'row_above':
        _call('writer.table', {'block': block, 'rows': true, 'at': row, 'count': 1});
      case 'row_below':
        _call('writer.table', {'block': block, 'rows': true, 'at': row + 1, 'count': 1});
      case 'col_left':
        _call('writer.table', {'block': block, 'rows': false, 'at': col, 'count': 1});
      case 'col_right':
        _call('writer.table', {'block': block, 'rows': false, 'at': col + 1, 'count': 1});
      case 'del_row':
        _call('writer.table', {'block': block, 'rows': true, 'at': row, 'count': -1});
      case 'del_col':
        _call('writer.table', {'block': block, 'rows': false, 'at': col, 'count': -1});
      case 'del_table':
        _call('writer.remove_block', {'at': block});
    }
    _reload();
  }

  // ---- find / replace -----------------------------------------------------------------

  void _find({bool forward = true}) {
    final needle = _findText.text;
    if (needle.isEmpty) return;
    final hits = _call('writer.find', {'needle': needle, 'match_case': _matchCase}) as List<dynamic>? ?? [];
    setState(() {
      _hits = hits;
      if (hits.isEmpty) {
        _hitIndex = -1;
      } else {
        _hitIndex = forward ? (_hitIndex + 1) % hits.length : (_hitIndex - 1 + hits.length) % hits.length;
      }
    });
    if (_hitIndex >= 0) {
      final hit = hits[_hitIndex] as Map<String, dynamic>;
      final ref = ParaRef.fromJson(hit['para'] as Map<String, dynamic>);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _select(DocRange(DocPos(ref, hit['start'] as int), DocPos(ref, hit['end'] as int)), reveal: false);
        final ctx = _focus[ref.key]?.context;
        if (ctx != null) Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 150));
      });
    }
  }

  void _replaceAll() {
    final count = _call('writer.replace_all', {
      'needle': _findText.text,
      'replacement': _replaceText.text,
      'match_case': _matchCase,
    });
    _reload();
    if (count is int && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t('Replaced {n} occurrence(s).', {'n': count}))));
    }
  }

  void openFind() => setState(() => _showFind = true);

  // ---- UI ----------------------------------------------------------------------------

  double get _scale => 1.3333 * _zoom; // points to logical pixels

  double _pt(String key, double fallback) => ((_page[key] as num?)?.toDouble() ?? fallback);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pageWidth = _pt('width', 595) * _scale;
    final pageHeight = _pt('height', 842) * _scale;
    final margin = _pt('margin', 56) * _scale;
    final narrow = MediaQuery.sizeOf(context).width < pageWidth + 32;
    final effMargin = narrow ? 16.0 : margin;
    final sheets = _buildSheets(theme);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): openFind,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): openFind,
        const SingleActivator(LogicalKeyboardKey.keyP, control: true): _print,
        const SingleActivator(LogicalKeyboardKey.keyP, meta: true): _print,
      },
      child: Column(
        children: [
          _toolbar(theme),
          if (_frame != null && _frame! < _blocks.length) _frameBar(theme, _frame!),
          if (_showFind) _findBar(theme),
          const Divider(height: 1),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _pages(theme, sheets, narrow: narrow, pageWidth: pageWidth, pageHeight: pageHeight, effMargin: effMargin)),
                if (_showChat) ...[
                  const VerticalDivider(width: 1),
                  SizedBox(
                    width: 380,
                    child: ChatPanel(
                      folder: folderOf(widget.doc.path),
                      onNewDocument: (h) => widget.onNewDocument != null ? widget.onNewDocument!(h) : core({'op': 'close', 'doc': h}),
                      onInsert: _insertAnswer,
                      onClose: () => setState(() => _showChat = false),
                    ),
                  ),
                ],
              ],
            ),
          ),
          _statusBar(theme),
        ],
      ),
    );
  }

  Widget _pages(ThemeData theme, List<List<Widget>> sheets,
      {required bool narrow, required double pageWidth, required double pageHeight, required double effMargin}) {
    return ColoredBox(
      key: _viewportKey,
      color: theme.brightness == Brightness.dark ? const Color(0xFF202124) : const Color(0xFFE8E6E1),
      child: Scrollbar(
        controller: _scroll,
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.symmetric(vertical: narrow ? 0 : 24, horizontal: narrow ? 0 : 16),
          child: Center(
            // Presses anywhere on the pages keep the focus in the document.
            child: TextFieldTapRegion(
              child: Column(
                children: [
                  for (var i = 0; i < sheets.length; i++) ...[
                    if (i > 0) SizedBox(height: narrow ? 8 : 24),
                    _sheet(theme, i, sheets.length, sheets[i], _looks.forPage(i),
                        width: narrow ? double.infinity : pageWidth,
                        minHeight: narrow ? 0 : pageHeight,
                        margin: effMargin,
                        shadow: !narrow),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One page: header, body blocks, footer (pushed to the bottom).
  Widget _sheet(ThemeData theme, int index, int count, List<Widget> body, PageLook look,
      {required double width, required double minHeight, required double margin, required bool shadow}) {
    final header = _area(theme, 'header', index, count, look);
    final footer = _area(theme, 'footer', index, count, look);
    final gap = areaGap * _scale;
    final estimate = _areaEstimate(_header) + _areaEstimate(_footer);
    final bodyMin = (minHeight - 2 * margin - estimate).clamp(0.0, double.infinity);
    final dark = theme.brightness == Brightness.dark;
    // The paper is painted behind the content by a detector that receives
    // only the presses nothing on the page takes (margins, gaps between and
    // below paragraphs) and puts the caret on the nearest line, as in Word;
    // dragging from there selects.
    // Text, pictures, tables and handles get their own taps first.
    return SizedBox(
      width: width,
      child: Stack(
        children: [
          Positioned.fill(
            child: MouseSelect(
              page: this,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => _placeCaretAt(d.globalPosition),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: look.background ?? (dark ? const Color(0xFF2B2B2B) : Colors.white),
                    boxShadow: shadow ? const [BoxShadow(blurRadius: 6, color: Color(0x33000000))] : null,
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.all(margin),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (header != null) ...[header, SizedBox(height: gap)],
                ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bodyMin),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: body),
                ),
                if (footer != null) ...[SizedBox(height: gap), footer],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Rough height of a header or footer in logical pixels, to size the body
  /// so the footer sits near the bottom of the page.
  double _areaEstimate(List<dynamic> paras) {
    if (paras.isEmpty) return 0;
    var h = areaGap;
    for (final p in paras.cast<Map<String, dynamic>>()) {
      var size = 12.0;
      for (final r in (p['runs'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final s = (r['size'] as num?)?.toDouble() ?? 12.0;
        if (s > size) size = s;
      }
      h += size * 1.4 + 5 + ((p['space_before'] as num?) ?? 0).toDouble();
    }
    return h * _scale;
  }

  /// The header or footer of a page: editable on the first page, a
  /// read-only copy with the page's field values on the others (tap to edit).
  Widget? _area(ThemeData theme, String area, int index, int count, PageLook look) {
    final paras = (area == 'header' ? _header : _footer).cast<Map<String, dynamic>>();
    if (paras.isEmpty) return null;
    final guide = BorderSide(color: theme.colorScheme.outlineVariant, width: 1);
    final Widget content;
    if (index == 0) {
      final labels = listLabels(paras);
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < paras.length; i++)
            _para(area == 'header' ? ParaRef.header(i) : ParaRef.footer(i), paras[i], labels[i], theme, look: look),
        ],
      );
    } else {
      final ink = PageInk(
        text: theme.colorScheme.onSurface,
        line: theme.colorScheme.outline,
        link: theme.colorScheme.primary,
        shade: theme.colorScheme.surfaceContainerHighest,
      );
      content = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _focusPara(area == 'header' ? const ParaRef.header(0) : const ParaRef.footer(0), 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: staticParagraphs(paras, _scale, ink, page: index + 1, pages: count, look: look),
        ),
      );
    }
    return Tooltip(
      message: t(area == 'header' ? 'Header' : 'Footer'),
      waitDuration: const Duration(seconds: 1),
      child: Container(
        decoration: BoxDecoration(border: area == 'header' ? Border(bottom: guide) : Border(top: guide)),
        child: content,
      ),
    );
  }

  /// Body blocks grouped into pages at forced page breaks.
  List<List<Widget>> _buildSheets(ThemeData theme) {
    final sheets = <List<Widget>>[[]];
    final counters = List<int>.filled(10, 0);
    var look = _looks.forPage(0);
    for (var b = 0; b < _blocks.length; b++) {
      final block = _blocks[b] as Map<String, dynamic>;
      switch (block['type']) {
        case 'paragraph':
          String? label;
          final kind = block['kind'] as String;
          final level = (block['level'] as int?) ?? 0;
          if (kind == 'numbered') {
            counters[level]++;
            for (var l = level + 1; l < 10; l++) {
              counters[l] = 0;
            }
            label = '${counters[level]}.';
          } else if (kind == 'bullet') {
            label = const ['•', '◦', '▪'][level % 3];
          } else {
            counters.fillRange(0, 10, 0);
          }
          sheets.last.add(_para(ParaRef(b), block, label, theme, look: look));
        case 'table':
          counters.fillRange(0, 10, 0);
          sheets.last.add(_table(b, block, theme, look));
        case 'page_break':
          sheets.add([]);
          look = _looks.forPage(sheets.length - 1);
        case 'image' || 'diagram' || 'drawing':
          counters.fillRange(0, 10, 0);
          sheets.last.add(_frameBlock(b, block, theme));
      }
    }
    return sheets;
  }

  Widget _para(ParaRef ref, Map<String, dynamic> block, String? label, ThemeData theme, {PageLook look = PageLook.plain}) {
    final c = _controllers[ref.key];
    final f = _focus[ref.key];
    if (c == null || f == null) return const SizedBox.shrink();
    return KeyedSubtree(
      key: ValueKey('para-${ref.key}'),
      child: ParaField(
        // Follows its controller when typeOver moves that to another place.
        key: GlobalObjectKey(c),
        paraRef: ref,
        controller: c,
        focusNode: f,
        kind: block['kind'] as String,
        level: (block['level'] as int?) ?? 0,
        align: block['align'] as String? ?? 'left',
        label: label,
        scale: _scale,
        page: this,
        indent: ((block['indent'] as num?) ?? 0).toDouble(),
        spaceBefore: ((block['space_before'] as num?) ?? 0).toDouble(),
        look: look,
      ),
    );
  }

  Widget _table(int b, Map<String, dynamic> block, ThemeData theme, PageLook look) {
    final rows = block['rows'] as List<dynamic>;
    final borderless = block['borders'] == false;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: borderless ? 0 : 6),
      child: tableLayout(
        table: block,
        scale: _scale,
        // Borderless tables (label sheets) show faint guides on screen only.
        borderColor: borderless ? theme.colorScheme.outlineVariant.withValues(alpha: 0.6) : theme.colorScheme.outline,
        cell: (r, c) {
          final paras = (rows[r] as List<dynamic>)[c] as List<dynamic>;
          return GestureDetector(
            onSecondaryTapDown: (d) => _cellMenu(d.globalPosition, b, r, c),
            onLongPressStart: (d) => _cellMenu(d.globalPosition, b, r, c),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var p = 0; p < paras.length; p++)
                  _para(ParaRef(b, [r, c, p]), paras[p] as Map<String, dynamic>, null, theme, look: look),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _cellMenu(Offset pos, int block, int row, int col) async {
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        PopupMenuItem(value: 'row_above', child: Text(t('Insert row above'))),
        PopupMenuItem(value: 'row_below', child: Text(t('Insert row below'))),
        PopupMenuItem(value: 'col_left', child: Text(t('Insert column left'))),
        PopupMenuItem(value: 'col_right', child: Text(t('Insert column right'))),
        PopupMenuDivider(),
        PopupMenuItem(value: 'del_row', child: Text(t('Delete row'))),
        PopupMenuItem(value: 'del_col', child: Text(t('Delete column'))),
        PopupMenuItem(value: 'del_table', child: Text(t('Delete table'))),
      ],
    );
    if (action != null) _tableAction(block, row, col, action);
  }

  Widget _toolbar(ThemeData theme) {
    final attrs = _attrsAtSelection();
    final para = _paraJson(_current);
    final kind = para?['kind'] as String? ?? 'normal';
    final level = para?['level'] as int? ?? 0;
    final styleValue = kind == 'heading' ? 'heading$level' : kind;
    Widget toggle(String name, IconData icon, String tip) => IconButton(
          tooltip: t(tip),
          isSelected: attrs[name] == true,
          icon: Icon(icon),
          onPressed: () => toggleAttr(name),
        );
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: Row(
          children: [
            IconButton(tooltip: t('Undo (Ctrl+Z)'), icon: Icon(Icons.undo), onPressed: widget.doc.canUndo ? undo : null),
            IconButton(tooltip: t('Redo (Ctrl+Y)'), icon: Icon(Icons.redo), onPressed: widget.doc.canRedo ? redo : null),
            _Sep(),
            DropdownButton<String>(
              value: ['normal', 'title', 'heading1', 'heading2', 'heading3', 'heading4', 'heading5', 'heading6', 'quote', 'code']
                      .contains(styleValue)
                  ? styleValue
                  : 'normal',
              underline: SizedBox.shrink(),
              items: [
                DropdownMenuItem(value: 'normal', child: Text(t('Body text'))),
                DropdownMenuItem(value: 'title', child: Text(t('Title'))),
                DropdownMenuItem(value: 'heading1', child: Text(t('Heading 1'))),
                DropdownMenuItem(value: 'heading2', child: Text(t('Heading 2'))),
                DropdownMenuItem(value: 'heading3', child: Text(t('Heading 3'))),
                DropdownMenuItem(value: 'heading4', child: Text(t('Heading 4'))),
                DropdownMenuItem(value: 'heading5', child: Text(t('Heading 5'))),
                DropdownMenuItem(value: 'heading6', child: Text(t('Heading 6'))),
                DropdownMenuItem(value: 'quote', child: Text(t('Quotation'))),
                DropdownMenuItem(value: 'code', child: Text(t('Preformatted'))),
              ],
              onChanged: (v) {
                if (v == null) return;
                if (v.startsWith('heading')) {
                  _setKind('heading', int.parse(v.substring(7)));
                } else {
                  _setKind(v);
                }
              },
            ),
            const _Sep(),
            toggle('bold', Icons.format_bold, 'Bold (Ctrl+B)'),
            toggle('italic', Icons.format_italic, 'Italic (Ctrl+I)'),
            toggle('underline', Icons.format_underlined, 'Underline (Ctrl+U)'),
            toggle('strike', Icons.format_strikethrough, 'Strike-through'),
            toggle('code', Icons.code, 'Monospace'),
            toggle('superscript', Icons.superscript, 'Superscript (Ctrl+Shift+P)'),
            toggle('subscript', Icons.subscript, 'Subscript (Ctrl+Shift+B)'),
            _fontMenu(attrs),
            _colorMenu('Text colour', Icons.format_color_text, _textColors, 'color'),
            _colorMenu('Highlight', Icons.border_color, _highlights, 'highlight'),
            PopupMenuButton<double?>(
              tooltip: t('Font size'),
              icon: const Icon(Icons.format_size),
              itemBuilder: (_) => [
                PopupMenuItem(value: -1, child: Text(t('Default'))),
                for (final s in const [8.0, 10.0, 11.0, 12.0, 14.0, 16.0, 18.0, 24.0, 32.0, 48.0])
                  PopupMenuItem(value: s, child: Text('${s.toInt()} pt')),
              ],
              onSelected: (s) => _format({
                'patch': {'size': s == -1 ? null : s},
              }),
            ),
            IconButton(tooltip: t('Hyperlink'), icon: const Icon(Icons.link), onPressed: _editLink),
            const _Sep(),
            IconButton(tooltip: t('Align left'), isSelected: para?['align'] == 'left', icon: const Icon(Icons.format_align_left), onPressed: () => _setAlign('left')),
            IconButton(tooltip: t('Centre'), isSelected: para?['align'] == 'center', icon: const Icon(Icons.format_align_center), onPressed: () => _setAlign('center')),
            IconButton(tooltip: t('Align right'), isSelected: para?['align'] == 'right', icon: const Icon(Icons.format_align_right), onPressed: () => _setAlign('right')),
            IconButton(tooltip: t('Justify'), isSelected: para?['align'] == 'justify', icon: const Icon(Icons.format_align_justify), onPressed: () => _setAlign('justify')),
            const _Sep(),
            IconButton(tooltip: t('Bulleted list'), isSelected: kind == 'bullet', icon: const Icon(Icons.format_list_bulleted), onPressed: () => _toggleList('bullet')),
            IconButton(tooltip: t('Numbered list'), isSelected: kind == 'numbered', icon: const Icon(Icons.format_list_numbered), onPressed: () => _toggleList('numbered')),
            IconButton(tooltip: t('Decrease indent (Shift+Tab)'), icon: const Icon(Icons.format_indent_decrease), onPressed: () => _indentButton(-1)),
            IconButton(tooltip: t('Increase indent (Tab)'), icon: const Icon(Icons.format_indent_increase), onPressed: () => _indentButton(1)),
            const _Sep(),
            IconButton(tooltip: t('Insert table'), icon: const Icon(Icons.table_chart_outlined), onPressed: _current.isBody ? _insertTable : null),
            IconButton(tooltip: t('Insert page break'), icon: const Icon(Icons.insert_page_break_outlined), onPressed: _current.isBody ? _insertPageBreak : null),
            PopupMenuButton<String>(
              tooltip: t('Insert picture, diagram or drawing'),
              icon: const Icon(Icons.add_photo_alternate_outlined),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'picture', child: ListTile(leading: const Icon(Icons.image_outlined), title: Text(t('Picture…')))),
                PopupMenuItem(value: 'diagram', child: ListTile(leading: const Icon(Icons.account_tree_outlined), title: Text(t('Diagram (Mermaid)…')))),
                PopupMenuItem(value: 'drawing', child: ListTile(leading: const Icon(Icons.draw_outlined), title: Text(t('Drawing')))),
              ],
              onSelected: (v) => switch (v) {
                'picture' => _insertPicture(),
                'diagram' => _insertDiagram(),
                _ => _insertDrawing(),
              },
            ),
            _pageMenu(),
            IconButton(tooltip: t('Print (Ctrl+P)'), icon: const Icon(Icons.print_outlined), onPressed: _print),
            PopupMenuButton<String>(
              tooltip: t('Convert text'),
              icon: const Icon(Icons.sync_alt),
              itemBuilder: (_) => convertMenuItems(),
              onSelected: _convertText,
            ),
            IconButton(tooltip: t('Find & replace (Ctrl+F)'), icon: const Icon(Icons.find_replace), onPressed: () => setState(() => _showFind = !_showFind)),
          ],
        ),
      ),
    );
  }

  /// The font of the selection, with every bundled font, and the dialog
  /// for fonts and colours at other scopes.
  Widget _fontMenu(Map<String, dynamic> attrs) {
    const more = '\u0000more', automatic = '\u0000auto';
    final own = attrs['font'] as String?;
    final known = documentFonts.any((f) => f.$1 == own);
    // The font text without its own is drawn in, named in the tooltip.
    final inherited = _looks.forPage(_pageOf(_current)).font ?? documentFonts.first.$1;
    return PopupMenuButton<String>(
      tooltip: '${t('Font')}: ${own ?? inherited}',
      icon: const Icon(Icons.font_download_outlined),
      itemBuilder: (_) => [
        CheckedPopupMenuItem(value: automatic, checked: own == null, child: Text('${t('Automatic')} ($inherited)')),
        const PopupMenuDivider(),
        if (own != null && !known) CheckedPopupMenuItem(value: own, checked: true, child: Text(own)),
        for (final (name, family) in documentFonts)
          CheckedPopupMenuItem(value: name, checked: own == name, child: Text(name, style: TextStyle(fontFamily: family))),
        const PopupMenuDivider(),
        PopupMenuItem(value: more, child: Text(t('Fonts and colours…'))),
      ],
      onSelected: (v) => switch (v) {
        more => _fontsDialog(),
        automatic => _setFont(null),
        _ => _setFont(v),
      },
    );
  }

  Widget _pageMenu() {
    PopupMenuItem<String> item(String value, IconData icon, String label, {bool? checked, bool enabled = true}) =>
        PopupMenuItem(
          value: value,
          enabled: enabled,
          child: Row(children: [
            Icon(checked == true ? Icons.check_box_outlined : (checked == false ? Icons.check_box_outline_blank : icon), size: 20),
            const SizedBox(width: 12),
            Expanded(child: Text(label)),
          ]),
        );
    return PopupMenuButton<String>(
      tooltip: t('Page layout'),
      // Labelled, so page setup, header, footer and the envelope, label and
      // index card wizards are easy to find.
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.article_outlined),
          const SizedBox(width: 6),
          Text(t('Page')),
          const Icon(Icons.arrow_drop_down),
        ]),
      ),
      itemBuilder: (_) => [
        item('setup', Icons.crop_portrait, t('Page setup…')),
        item('styles', Icons.palette_outlined, t('Page styles…')),
        item('fonts', Icons.format_color_text, t('Fonts and colours…')),
        item('header', Icons.vertical_align_top, t('Header'), checked: _header.isNotEmpty),
        item('footer', Icons.vertical_align_bottom, t('Footer'), checked: _footer.isNotEmpty),
        item('page_number', Icons.tag, t('Insert page number')),
        item('page_count', Icons.numbers, t('Insert page count')),
        item('letterhead', Icons.badge_outlined, t('Letterhead…')),
        const PopupMenuDivider(),
        item('envelope', Icons.mail_outline, t('New envelope…')),
        item('labels', Icons.label_outline, t('New labels…')),
        item('cards', Icons.style_outlined, t('New index cards…')),
        const PopupMenuDivider(),
        item('pdf', Icons.picture_as_pdf_outlined, t('Export as PDF…')),
      ],
      onSelected: (v) => switch (v) {
        'setup' => _pageSetup(),
        'styles' => _pageStyles(),
        'fonts' => _fontsDialog(),
        'header' || 'footer' => _toggleArea(v),
        'page_number' || 'page_count' => _insertField(v),
        'letterhead' => _letterhead(),
        'envelope' => _newFromWizard(showEnvelopeDialog),
        'labels' => _newFromWizard(showLabelsDialog),
        'cards' => _newFromWizard(showIndexCardsDialog),
        'pdf' => _print(pdfOnly: true),
        _ => null,
      },
    );
  }

  Widget _colorMenu(String tip, IconData icon, List<Color?> colors, String attr) {
    return PopupMenuButton<int>(
      tooltip: t(tip),
      icon: Icon(icon),
      itemBuilder: (_) => [
        for (var i = 0; i < colors.length; i++)
          PopupMenuItem(
            value: i,
            child: Row(children: [
              Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  color: colors[i],
                  border: Border.all(color: Colors.grey),
                ),
                child: colors[i] == null ? const Icon(Icons.close, size: 16) : null,
              ),
              const SizedBox(width: 12),
              Text(colors[i] == null ? 'Automatic / none' : hexOf(colors[i]!)),
            ]),
          ),
      ],
      onSelected: (i) => _format({
        'patch': {attr: colors[i] == null ? null : hexOf(colors[i]!)},
      }),
    );
  }

  Widget _findBar(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: TextField(
                controller: _findText,
                inputFormatters: [_findTranslit],
                autofocus: true,
                decoration: InputDecoration(isDense: true, hintText: t('Find'), prefixIcon: Icon(Icons.search)),
                onSubmitted: (_) => _find(),
              ),
            ),
            IconButton(tooltip: t('Previous'), icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _find(forward: false)),
            IconButton(tooltip: t('Next'), icon: const Icon(Icons.keyboard_arrow_down), onPressed: _find),
            Text(_hits.isEmpty ? '' : '${_hitIndex + 1} / ${_hits.length}'),
            SizedBox(
              width: 220,
              child: TextField(
                controller: _replaceText,
                inputFormatters: [_replaceTranslit],
                decoration: InputDecoration(isDense: true, hintText: t('Replace with')),
              ),
            ),
            OutlinedButton(onPressed: _replaceAll, child: Text(t('Replace all'))),
            FilterChip(label: Text(t('Match case')), selected: _matchCase, onSelected: (v) => setState(() => _matchCase = v)),
            IconButton(tooltip: t('Close'), icon: const Icon(Icons.close), onPressed: () => setState(() => _showFind = false)),
          ],
        ),
      ),
    );
  }

  Widget _statusBar(ThemeData theme) {
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                t('{w} words · {c} characters · {p} paragraphs', {'w': _stats['words'] ?? 0, 'c': _stats['chars'] ?? 0, 'p': _stats['paragraphs'] ?? 0}),
                style: theme.textTheme.bodySmall,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Voice input and the AI chat live here, always visible, rather
            // than at the end of the long formatting toolbar.
            VoiceButton(onText: _insertDictation),
            IconButton(
              iconSize: 20,
              tooltip: t('AI chat'),
              isSelected: _showChat,
              icon: const Icon(Icons.auto_awesome_outlined),
              onPressed: () => setState(() => _showChat = !_showChat),
            ),
            const SizedBox(height: 24, child: VerticalDivider(width: 12)),
            IconButton(iconSize: 18, tooltip: t('Zoom out'), icon: const Icon(Icons.zoom_out), onPressed: () => setState(() => _zoom = (_zoom - 0.1).clamp(0.5, 3.0))),
            Text('${(_zoom * 100).round()}%', style: theme.textTheme.bodySmall),
            IconButton(iconSize: 18, tooltip: t('Zoom in'), icon: const Icon(Icons.zoom_in), onPressed: () => setState(() => _zoom = (_zoom + 0.1).clamp(0.5, 3.0))),
          ],
        ),
      ),
    );
  }
}

class _Sep extends StatelessWidget {
  const _Sep();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(height: 28, child: VerticalDivider(width: 12));
}
