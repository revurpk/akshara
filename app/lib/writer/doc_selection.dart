// The Writer selection. Each paragraph is its own text field, so a selection
// across paragraphs cannot live in one of them: the page keeps it as a
// DocRange, every paragraph paints its part, and the fields' keyboard, mouse
// and clipboard actions are routed to the page.

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'writer_page.dart';

/// A place in the document: a paragraph and a UTF-16 offset in it.
class DocPos implements Comparable<DocPos> {
  const DocPos(this.para, this.offset, [this.affinity = TextAffinity.downstream]);

  DocPos.at(this.para, TextPosition p)
      : offset = p.offset,
        affinity = p.affinity;

  final ParaRef para;
  final int offset;

  /// Which line the caret is on where a line wraps.
  final TextAffinity affinity;

  TextPosition get position => TextPosition(offset: offset, affinity: affinity);

  Map<String, Object?> toJson() => {'para': para.toJson(), 'at': offset};

  @override
  int compareTo(DocPos other) {
    final c = para.compareTo(other.para);
    return c != 0 ? c : offset.compareTo(other.offset);
  }

  @override
  bool operator ==(Object other) =>
      other is DocPos && other.para == para && other.offset == offset && other.affinity == affinity;

  @override
  int get hashCode => Object.hash(para, offset, affinity);
}

/// A selection from [anchor] (where it began) to [extent] (the moving end).
class DocRange {
  const DocRange(this.anchor, this.extent, {this.all = false});

  final DocPos anchor;
  final DocPos extent;

  /// Select All: also covers pictures before the first paragraph.
  final bool all;

  bool get isCollapsed => !all && anchor.compareTo(extent) == 0;
  DocPos get start => anchor.compareTo(extent) <= 0 ? anchor : extent;
  DocPos get end => anchor.compareTo(extent) <= 0 ? extent : anchor;

  /// The selected part of a paragraph of [length], and whether the selection
  /// goes on after it; null when the paragraph is outside.
  (int, int, bool)? partOf(ParaRef ref, int length) {
    final s = start, e = end;
    if (ref.area != s.para.area || ref.compareTo(s.para) < 0 || ref.compareTo(e.para) > 0) return null;
    final from = ref == s.para ? s.offset.clamp(0, length) : 0;
    final to = ref == e.para ? e.offset.clamp(0, length) : length;
    return to < from ? null : (from, to, ref != e.para);
  }

  /// Whether the body block [block] (a picture, drawing or diagram) is
  /// inside the selection.
  bool coversBlock(int block) => all || (start.para.isBody && block > start.para.block && block < end.para.block);
}

/// Paints the selected part of one paragraph, behind its text.
class SelectionPainter extends CustomPainter {
  SelectionPainter({
    required this.page,
    required this.controller,
    required this.paraRef,
    required this.box,
    required this.editable,
    required this.color,
  }) : super(repaint: Listenable.merge([page.range, controller]));

  final WriterPageState page;
  final TextEditingController controller;
  final ParaRef paraRef;

  /// The box painted on, and the text inside it.
  final RenderBox? Function() box;
  final RenderEditable? Function() editable;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final part = page.selectedPart(paraRef, controller.text.length);
    final text = editable(), own = box();
    if (part == null || text == null || own == null || !text.hasSize) return;
    final origin = text.localToGlobal(Offset.zero, ancestor: own);
    final paint = Paint()..color = color;
    final (start, end, goesOn) = part;
    if (end > start) {
      for (final b in text.getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: end))) {
        canvas.drawRect(b.toRect().shift(origin), paint);
      }
    }
    if (goesOn) {
      // The end of the paragraph is selected too; this also makes selected
      // empty paragraphs visible.
      final caret = text.getLocalRectForCaret(TextPosition(offset: end)).shift(origin);
      canvas.drawRect(Rect.fromLTWH(caret.left, caret.top, caret.height * 0.3, caret.height), paint);
    }
  }

  @override
  bool shouldRepaint(SelectionPainter oldDelegate) => true;
}

/// An [Action] that asks the page first and otherwise does what the text
/// field would have done.
class DocAction<T extends Intent> extends Action<T> {
  DocAction(this.handle);

  /// Returns whether the page dealt with the intent.
  final bool Function(T intent) handle;

  @override
  Object? invoke(T intent) {
    if (handle(intent)) return null;
    final field = callingAction;
    return field != null && field.isActionEnabled ? field.invoke(intent) : null;
  }
}

/// Takes every press of the main mouse button (and of the right button where
/// [claimSecondary] says so) before the text fields do, and follows the
/// pointer wherever it goes until the button is released.
class MouseSelectRecognizer extends OneSequenceGestureRecognizer {
  MouseSelectRecognizer() : super(supportedDevices: const {PointerDeviceKind.mouse});

  void Function(PointerDownEvent event)? onDown;
  void Function(Offset global)? onMove;
  VoidCallback? onEnd;
  bool Function(Offset global)? claimSecondary;

  int? _pointer;

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (!super.isPointerAllowed(event) || _pointer != null) return false;
    if (event.buttons == kSecondaryButton) return claimSecondary?.call(event.position) ?? false;
    return event.buttons == kPrimaryButton;
  }

  // Other buttons and devices are simply not for this recognizer.
  @override
  void handleNonAllowedPointer(PointerDownEvent event) {}

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    resolve(GestureDisposition.accepted);
    onDown?.call(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) onMove?.call(event.position);
    stopTrackingIfPointerNoLongerDown(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) => _end();

  void _end() {
    if (_pointer == null) return;
    _pointer = null;
    onEnd?.call();
  }

  @override
  void dispose() {
    _end();
    super.dispose();
  }

  @override
  String get debugDescription => 'mouse selection';
}

/// Makes [child] select text with the mouse: in the paragraph [paraRef], or
/// in the body text nearest to the pointer.
class MouseSelect extends StatelessWidget {
  const MouseSelect({super.key, required this.page, this.paraRef, required this.child});

  final WriterPageState page;
  final ParaRef? paraRef;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
        gestures: {
          MouseSelectRecognizer: GestureRecognizerFactoryWithHandlers<MouseSelectRecognizer>(
            MouseSelectRecognizer.new,
            (r) => r
              ..onDown = ((e) => page.onMouseDown(e, paraRef))
              ..onMove = page.onMouseMove
              ..onEnd = page.onMouseUp
              ..claimSecondary = page.claimsRightClick,
          ),
        },
        child: child,
      );
}

/// Text typed, or composed with an input method, over a selection across
/// paragraphs replaces the whole selection.
class TypeOverFormatter extends TextInputFormatter {
  TypeOverFormatter({required this.active, required this.typeOver});

  /// Whether there is such a selection.
  final bool Function() active;

  /// Deletes the selection and returns the field's new value, or null if
  /// that failed.
  final TextEditingValue? Function() typeOver;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) {
    if (!active() || oldValue.text == newValue.text) return newValue;
    final old = oldValue.text, text = newValue.text;
    // What was typed: the part between the unchanged start and end.
    final caret = oldValue.selection.isValid ? oldValue.selection.extentOffset : old.length;
    var prefix = 0;
    while (prefix < caret && prefix < text.length && old[prefix] == text[prefix]) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < old.length - caret &&
        suffix < text.length - prefix &&
        old[old.length - 1 - suffix] == text[text.length - 1 - suffix]) {
      suffix++;
    }
    final typed = text.substring(prefix, text.length - suffix);
    final now = typeOver();
    if (now == null) return oldValue;
    final at = now.selection.extentOffset;
    int move(int offset) => at + (offset - prefix).clamp(0, typed.length);
    return TextEditingValue(
      text: now.text.replaceRange(at, at, typed),
      selection: TextSelection.collapsed(
        offset: newValue.selection.isValid ? move(newValue.selection.extentOffset) : at + typed.length,
      ),
      composing: newValue.composing.isValid
          ? TextRange(start: move(newValue.composing.start), end: move(newValue.composing.end))
          : TextRange.empty,
    );
  }
}
