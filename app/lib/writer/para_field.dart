// One editable paragraph: a text field that paints attributed runs.

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/fonts.dart';
import '../core/translit.dart';
import 'doc_selection.dart';
import '../l10n/l10n.dart';
import 'page_look.dart';
import 'writer_page.dart';

Color? _parseColor(Object? hex) => parseHexColor(hex);

// Characters the bundled Noto fonts have superscript / subscript glyphs for
// (their `sups` / `subs` features). Those are drawn with the feature at full
// size, which raises or lowers them properly. Flutter cannot shift the
// baseline of editable text, so other characters are only drawn smaller.
const _supsGlyphs = '0123456789+-=()n';
const _subsGlyphs = '0123456789+-=()hklmnpst';

/// Shading behind fields (page number, page count) in the editor.
const fieldShade = Color(0x33808080);

/// The text of a run as shown: fields show their value for [page] of
/// [pages] when given (read-only views), else their stored text.
String runText(Map<String, dynamic> run, {int? page, int? pages}) {
  final field = run['field'];
  if (field == 'page_number' && page != null) return '$page';
  if (field == 'page_count' && pages != null) return '$pages';
  return run['text'] as String;
}

/// Spans for attributed runs. [shadeFields] marks fields with a grey
/// background (editor only, never printed).
List<InlineSpan> runSpans(
  List<Map<String, dynamic>> runs,
  TextStyle base,
  Color linkColor, {
  int? page,
  int? pages,
  bool shadeFields = false,
}) {
  final out = <InlineSpan>[];
  for (final run in runs) {
    final text = runText(run, page: page, pages: pages);
    if (text.isEmpty) continue;
    final sup = run['superscript'] == true, sub = run['subscript'] == true;
    if (!sup && !sub) {
      out.add(TextSpan(text: text, style: runStyle(run, base, linkColor, shadeFields: shadeFields)));
      continue;
    }
    // Split into pieces the font can raise / lower and pieces it cannot.
    final glyphs = sup ? _supsGlyphs : _subsGlyphs;
    var start = 0;
    while (start < text.length) {
      final covered = glyphs.contains(text[start]);
      var end = start + 1;
      while (end < text.length && glyphs.contains(text[end]) == covered) {
        end++;
      }
      out.add(TextSpan(
        text: text.substring(start, end),
        style: runStyle(run, base, linkColor, shadeFields: shadeFields, fontRaises: covered),
      ));
      start = end;
    }
  }
  return out;
}

/// Style of one run. For super- and subscript, [fontRaises] says whether the
/// font has raised / lowered glyphs for the text.
TextStyle runStyle(
  Map<String, dynamic> run,
  TextStyle base,
  Color linkColor, {
  bool shadeFields = false,
  bool fontRaises = false,
}) {
  final decorations = <TextDecoration>[
    if (run['underline'] == true || run['link'] != null) TextDecoration.underline,
    if (run['strike'] == true) TextDecoration.lineThrough,
  ];
  final baseSize = base.fontSize ?? 16;
  // Run sizes are in points; the base style is already scaled from 12 pt.
  final size = run['size'] is num ? (run['size'] as num).toDouble() * (baseSize / 12) : baseSize;
  final sup = run['superscript'] == true, sub = run['subscript'] == true;
  final highlight = _parseColor(run['highlight']) ?? (shadeFields && run['field'] != null ? fieldShade : null);
  final font = run['font'];
  return TextStyle(
    fontWeight: run['bold'] == true ? FontWeight.bold : null,
    fontStyle: run['italic'] == true ? FontStyle.italic : null,
    decoration: decorations.isEmpty ? null : TextDecoration.combine(decorations),
    fontFamily: run['code'] == true ? monoFont : (font is String ? fontFamilyOf(font) : null),
    fontFamilyFallback: run['code'] != true && font is String ? namedFontFallback : null,
    color: _parseColor(run['color']) ?? (run['link'] != null ? linkColor : null),
    backgroundColor: highlight,
    fontSize: (sup || sub) && !fontRaises ? size * 0.65 : size,
    fontFeatures: !fontRaises
        ? null
        : sup
            ? const [FontFeature.superscripts()]
            : const [FontFeature.subscripts()],
  );
}

/// Base text style of a paragraph kind at [scale] logical pixels per point.
TextStyle paraTextStyle(String kind, int level, double scale) {
  final s = scale;
  final body = 12.0 * s;
  switch (kind) {
    case 'title':
      return TextStyle(fontSize: 28 * s, fontWeight: FontWeight.bold, height: 1.3);
    case 'heading':
      const sizes = [20.0, 17.0, 14.5, 13.0, 12.0, 12.0];
      return TextStyle(
        fontSize: sizes[(level - 1).clamp(0, 5)] * s,
        fontWeight: FontWeight.bold,
        fontStyle: level >= 5 ? FontStyle.italic : null,
        height: 1.3,
      );
    case 'quote':
      return TextStyle(fontSize: body, fontStyle: FontStyle.italic, height: 1.4);
    case 'code':
      return TextStyle(
        fontSize: 10 * s,
        fontFamily: monoFont,
        fontFamilyFallback: docFallback,
        height: 1.3,
      );
    default:
      return TextStyle(fontSize: body, height: 1.4);
  }
}

TextAlign paraTextAlign(String? align) => switch (align) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'justify' => TextAlign.justify,
      _ => TextAlign.left,
    };

/// Text controller that renders the paragraph's runs with their attributes.
class ParaController extends TextEditingController {
  ParaController(this.ref);

  /// The paragraph this controller edits now.
  ParaRef ref;

  /// The selection when the page last looked at it.
  TextSelection seen = const TextSelection.collapsed(offset: -1);

  List<Map<String, dynamic>> _runs = const [];

  /// The paragraph text as the core last reported it.
  String get coreText => _runs.map((r) => r['text'] as String).join();

  /// Replaces text and runs from core JSON (keeps the selection if possible).
  void setParagraph(Map<String, dynamic> para) {
    final runs = (para['runs'] as List<dynamic>).cast<Map<String, dynamic>>();
    final newText = runs.map((r) => r['text'] as String).join();
    _runs = runs;
    if (newText != text) {
      final sel = selection;
      value = TextEditingValue(
        text: newText,
        selection: sel.isValid && sel.end <= newText.length
            ? sel
            : TextSelection.collapsed(offset: newText.length),
      );
    } else {
      notifyListeners();
    }
  }

  /// Updates only the formatting (text already matches).
  void setRuns(Map<String, dynamic> para) {
    final runs = (para['runs'] as List<dynamic>).cast<Map<String, dynamic>>();
    if (runs.map((r) => r['text'] as String).join() == text) {
      _runs = runs;
      notifyListeners();
    } else {
      setParagraph(para);
    }
  }

  /// Attributes shared by all runs overlapping `start..end` (or of the
  /// character before `start` for a collapsed selection).
  Map<String, dynamic> attrsAt(int start, int end) {
    if (_runs.isEmpty) return const {};
    var pos = 0;
    Map<String, dynamic>? common;
    for (final run in _runs) {
      final len = (run['text'] as String).length;
      final runStart = pos, runEnd = pos + len;
      pos = runEnd;
      final overlaps = start == end
          ? (runStart < start && start <= runEnd) || (start == 0 && runStart == 0)
          : runStart < end && runEnd > start;
      if (!overlaps) continue;
      if (common == null) {
        common = Map.of(run)..remove('text');
      } else {
        common.removeWhere((k, v) => run[k] != v);
      }
      if (start == end) break;
    }
    return common ?? (Map.of(_runs.first)..remove('text'));
  }

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final joined = _runs.map((r) => r['text'] as String).join();
    if (joined != text || _runs.isEmpty || (withComposing && value.isComposingRangeValid)) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final base = style ?? const TextStyle();
    final linkColor = Theme.of(context).colorScheme.primary;
    return TextSpan(style: base, children: runSpans(_runs, base, linkColor, shadeFields: true));
  }
}

class ParaField extends StatefulWidget {
  const ParaField({
    super.key,
    required this.paraRef,
    required this.controller,
    required this.focusNode,
    required this.kind,
    required this.level,
    required this.align,
    required this.label,
    required this.scale,
    required this.page,
    this.indent = 0,
    this.spaceBefore = 0,
    this.look = PageLook.plain,
  });

  final ParaRef paraRef;
  final ParaController controller;
  final FocusNode focusNode;
  final String kind;
  final int level;
  final String align;
  final String? label;
  final double scale;
  final WriterPageState page;

  /// Left indent and space above, in points.
  final double indent;
  final double spaceBefore;

  /// Font and colours of the page the paragraph is on.
  final PageLook look;

  @override
  State<ParaField> createState() => _ParaFieldState();
}

class _ParaFieldState extends State<ParaField> {
  final _translit = TransliterationFormatter();
  late final _typeOver = TypeOverFormatter(
    active: () => widget.page.range.value != null,
    typeOver: () => widget.page.typeOver(widget.controller),
  );

  // Keep the text field (and its input connection) when the paragraph's
  // decoration changes, for example into a list item.
  final _fieldKey = GlobalKey();
  final _paintKey = GlobalKey();
  bool _hideCaret = false;

  /// The paragraph, also while a change that moved it is not yet built.
  ParaRef get _ref => widget.controller.ref;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
    widget.page.range.addListener(_updateCaret);
  }

  @override
  void didUpdateWidget(ParaField old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocus);
      widget.focusNode.addListener(_onFocus);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    widget.page.range.removeListener(_updateCaret);
    super.dispose();
  }

  void _onFocus() {
    if (widget.focusNode.hasFocus) widget.page.onFocused(_ref);
    _updateCaret();
  }

  /// No caret while text is selected across paragraphs.
  void _updateCaret() {
    final hide = widget.focusNode.hasFocus && widget.page.range.value != null;
    if (hide != _hideCaret && mounted) setState(() => _hideCaret = hide);
  }

  void _onChanged(String text) {
    final old = widget.controller.coreText;
    final sel = widget.controller.selection;
    // A newline typed without Shift (soft keyboards send no key events)
    // splits the paragraph; Shift+Enter keeps it as a line break.
    if (text.length == old.length + 1 &&
        sel.isCollapsed &&
        sel.baseOffset > 0 &&
        text[sel.baseOffset - 1] == '\n' &&
        !HardwareKeyboard.instance.isShiftPressed &&
        text.substring(0, sel.baseOffset - 1) + text.substring(sel.baseOffset) == old) {
      widget.controller.value = TextEditingValue(
        text: old,
        selection: TextSelection.collapsed(offset: sel.baseOffset - 1),
      );
      widget.page.onSplit(_ref, sel.baseOffset - 1, sel.baseOffset - 1);
      return;
    }
    widget.page.onTextChanged(_ref, text);
  }

  /// Keys that are not text editing shortcuts of every platform. Arrows,
  /// Home, End, Page Up/Down, Delete and the clipboard arrive as intents.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final page = widget.page;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    final shift = keys.isShiftPressed;
    final c = widget.controller;
    final sel = c.selection;
    final key = event.logicalKey;
    if (ctrl && shift && (key == LogicalKeyboardKey.keyP || key == LogicalKeyboardKey.keyB)) {
      // OpenOffice's shortcuts: Ctrl+Shift+P superscript, Ctrl+Shift+B subscript.
      page.toggleAttr(key == LogicalKeyboardKey.keyP ? 'superscript' : 'subscript');
      return KeyEventResult.handled;
    }
    if (ctrl && shift && key == LogicalKeyboardKey.keyV) {
      page.paste(plain: true);
      return KeyEventResult.handled;
    }
    if (keys.isControlPressed && !keys.isAltPressed && defaultTargetPlatform != TargetPlatform.macOS) {
      // Word's document and paragraph moves (Apple's arrive as intents).
      if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
        page.moveToEdge(key == LogicalKeyboardKey.end, extend: shift);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown) {
        page.moveByParagraph(key == LogicalKeyboardKey.arrowDown, extend: shift);
        return KeyEventResult.handled;
      }
    }
    if (ctrl) {
      if (key == LogicalKeyboardKey.keyB) {
        page.toggleAttr('bold');
      } else if (key == LogicalKeyboardKey.keyI) {
        page.toggleAttr('italic');
      } else if (key == LogicalKeyboardKey.keyU) {
        page.toggleAttr('underline');
      } else if (key == LogicalKeyboardKey.keyZ && !shift) {
        page.undo();
      } else if (key == LogicalKeyboardKey.keyY || (key == LogicalKeyboardKey.keyZ && shift)) {
        page.redo();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) && !shift) {
      final start = sel.isValid ? sel.start : c.text.length;
      final end = sel.isValid ? sel.end : c.text.length;
      page.onSplit(_ref, start, end);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      page.onIndent(_ref, shift ? -1 : 1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The text field's editing actions, which would stop at the edges of
  /// this paragraph.
  late final Map<Type, Action<Intent>> _actions = () {
    final page = widget.page;
    DocAction<T> move<T extends DirectionalCaretMovementIntent>(bool Function(bool forward, {required bool extend}) f) =>
        DocAction<T>((i) => f(i.forward, extend: !i.collapseSelection));
    DocAction<T> delete<T extends DirectionalTextEditingIntent>() => DocAction<T>((i) => page.onDelete(i.forward));
    return <Type, Action<Intent>>{
      ExtendSelectionByCharacterIntent: move<ExtendSelectionByCharacterIntent>(page.moveByCharacter),
      ExtendSelectionToNextWordBoundaryIntent: move<ExtendSelectionToNextWordBoundaryIntent>(page.moveByWord),
      ExtendSelectionToNextWordBoundaryOrCaretLocationIntent:
          move<ExtendSelectionToNextWordBoundaryOrCaretLocationIntent>(page.moveByWord),
      ExtendSelectionToLineBreakIntent: move<ExtendSelectionToLineBreakIntent>(page.moveToLineEdge),
      ExpandSelectionToLineBreakIntent: move<ExpandSelectionToLineBreakIntent>(page.moveToLineEdge),
      ExtendSelectionVerticallyToAdjacentLineIntent:
          move<ExtendSelectionVerticallyToAdjacentLineIntent>(page.moveByLine),
      ExtendSelectionVerticallyToAdjacentPageIntent:
          move<ExtendSelectionVerticallyToAdjacentPageIntent>(page.moveByPage),
      ExtendSelectionToNextParagraphBoundaryIntent:
          move<ExtendSelectionToNextParagraphBoundaryIntent>(page.moveByParagraph),
      ExtendSelectionToNextParagraphBoundaryOrCaretLocationIntent:
          move<ExtendSelectionToNextParagraphBoundaryOrCaretLocationIntent>(page.moveByParagraph),
      ExtendSelectionToDocumentBoundaryIntent: move<ExtendSelectionToDocumentBoundaryIntent>(page.moveToEdge),
      ExpandSelectionToDocumentBoundaryIntent: move<ExpandSelectionToDocumentBoundaryIntent>(page.moveToEdge),
      DeleteCharacterIntent: delete<DeleteCharacterIntent>(),
      DeleteToNextWordBoundaryIntent: delete<DeleteToNextWordBoundaryIntent>(),
      DeleteToLineBreakIntent: delete<DeleteToLineBreakIntent>(),
      SelectAllTextIntent: DocAction<SelectAllTextIntent>((_) => page.selectAll()),
      CopySelectionTextIntent: DocAction<CopySelectionTextIntent>((i) => page.copySelection(cut: i.collapseSelection)),
      PasteTextIntent: DocAction<PasteTextIntent>((_) {
        page.paste();
        return true;
      }),
    };
  }();

  Widget _contextMenu(BuildContext context, EditableTextState state) {
    final page = widget.page;
    void selectAll() {
      final at = state.contextMenuAnchors.primaryAnchor;
      state.hideToolbar();
      page.selectAll();
      // With a finger there is no Ctrl+C: offer what to do next.
      if (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS) {
        page.showRangeMenu(at);
      }
    }

    final items = [
      for (final item in state.contextMenuButtonItems.where((i) => i.type != ContextMenuButtonType.selectAll))
        switch (item.type) {
          ContextMenuButtonType.cut || ContextMenuButtonType.copy => item.copyWith(onPressed: () {
              state.hideToolbar();
              page.copySelection(cut: item.type == ContextMenuButtonType.cut);
            }),
          ContextMenuButtonType.paste => item.copyWith(onPressed: () {
              state.hideToolbar();
              page.paste();
            }),
          _ => item,
        },
      ContextMenuButtonItem(type: ContextMenuButtonType.selectAll, onPressed: selectAll),
      if (!state.textEditingValue.selection.isCollapsed)
        ContextMenuButtonItem(
          label: t('Convert text…'),
          onPressed: () {
            final at = state.contextMenuAnchors.primaryAnchor;
            state.hideToolbar();
            page.showConvertMenu(at);
          },
        ),
    ];
    return AdaptiveTextSelectionToolbar.buttonItems(anchors: state.contextMenuAnchors, buttonItems: items);
  }

  TextStyle _style(ThemeData theme) => paraTextStyle(widget.kind, widget.level, widget.scale);

  TextAlign get _textAlign => paraTextAlign(widget.align);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = widget.look.apply(_style(theme), theme.colorScheme.onSurface);
    final isHeading = widget.kind == 'heading' || widget.kind == 'title';
    // The page's selection is painted here instead of the text field's own,
    // so it looks the same within and across paragraphs.
    final selection = DefaultSelectionStyle.of(context).selectionColor ?? theme.colorScheme.primary.withValues(alpha: 0.4);
    Widget field = KeyedSubtree(
      key: _fieldKey,
      child: CustomPaint(
        key: _paintKey,
        painter: SelectionPainter(
          page: widget.page,
          controller: widget.controller,
          paraRef: widget.paraRef,
          box: () => _paintKey.currentContext?.findRenderObject() as RenderBox?,
          editable: () => widget.page.editableOf(widget.paraRef)?.renderEditable,
          color: selection,
        ),
        child: DefaultSelectionStyle.merge(
          selectionColor: Colors.transparent,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: Actions(
              actions: _actions,
              child: TextField(
                controller: widget.controller,
                focusNode: widget.focusNode,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                inputFormatters: [_typeOver, _translit],
                // Phonetic typing needs the raw letters, not autocorrected words.
                autocorrect: !TranslitSettings.instance.enabled,
                enableSuggestions: !TranslitSettings.instance.enabled,
                textAlign: _textAlign,
                style: style,
                decoration: const InputDecoration.collapsed(hintText: null),
                showCursor: _hideCaret ? false : null,
                onTap: widget.page.clearRange,
                onChanged: _onChanged,
                contextMenuBuilder: _contextMenu,
              ),
            ),
          ),
        ),
      ),
    );
    final indent = 18.0 * widget.scale * (widget.level + 1);
    if (widget.label != null) {
      field = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: indent,
            child: Padding(
              padding: EdgeInsets.only(right: 6 * widget.scale),
              child: Text(widget.label!, textAlign: TextAlign.right, style: style),
            ),
          ),
          Expanded(child: field),
        ],
      );
    } else if (widget.kind == 'quote') {
      field = Container(
        margin: EdgeInsets.symmetric(horizontal: 18 * widget.scale),
        padding: EdgeInsets.only(left: 10 * widget.scale),
        decoration: BoxDecoration(border: Border(left: BorderSide(color: theme.colorScheme.outline, width: 3))),
        child: field,
      );
    } else if (widget.kind == 'code') {
      field = Container(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        padding: EdgeInsets.symmetric(horizontal: 6 * widget.scale, vertical: 2),
        child: field,
      );
    }
    return Padding(
      padding: EdgeInsets.only(
        left: widget.indent * widget.scale,
        top: (isHeading ? 10 : 0) * widget.scale + widget.spaceBefore * widget.scale,
        bottom: (widget.kind == 'code' ? 0 : (isHeading ? 4 : 5)) * widget.scale,
      ),
      child: MouseSelect(page: widget.page, paraRef: widget.paraRef, child: field),
    );
  }
}
