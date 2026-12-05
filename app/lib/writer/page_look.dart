// How the text and paper of a page look: its page style's font and colours,
// falling back to the document's defaults (see `writer.page_styles`).

import 'package:material_ui/material_ui.dart';

import '../core/fonts.dart';

/// A `#rrggbb` colour from the core, or null.
Color? parseHexColor(Object? hex) {
  if (hex is! String || hex.length != 7 || !hex.startsWith('#')) return null;
  final v = int.tryParse(hex.substring(1), radix: 16);
  return v == null ? null : Color(0xFF000000 | v);
}

/// The font and colours text without its own takes on one page.
class PageLook {
  const PageLook({this.font, this.color, this.background});

  /// The application's document font, automatic colour, plain paper.
  static const plain = PageLook();

  /// Font name as documents store it (see [fontFamilyOf]).
  final String? font;

  /// Text colour.
  final Color? color;

  /// Paper colour.
  final Color? background;

  /// The text colour, where [automatic] is the colour on plain paper. On
  /// coloured paper automatic text is black or white, whichever reads.
  Color textColor(Color automatic) {
    if (color != null) return color!;
    final paper = background;
    if (paper == null) return automatic;
    return paper.computeLuminance() > 0.35 ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
  }

  /// A paragraph's base style on this page. Kinds with a family of their
  /// own (preformatted text) keep it.
  TextStyle apply(TextStyle base, Color automatic) {
    final own = base.fontFamily != null;
    return base.copyWith(
      color: textColor(automatic),
      fontFamily: base.fontFamily ?? (font == null ? docFont : fontFamilyOf(font!)),
      fontFamilyFallback: own || font == null ? docFallback : namedFontFallback,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PageLook && other.font == font && other.color == color && other.background == background;

  @override
  int get hashCode => Object.hash(font, color, background);
}

/// The document's page styles as looks, and which one each page uses.
class PageLooks {
  PageLooks._(this.styles, this.names, this._pageStyle, this.defaults);

  /// From the JSON of `writer.get` or `writer.page_styles`.
  factory PageLooks.fromJson(Map<String, dynamic> got) {
    final defaults = (got['defaults'] as Map<String, dynamic>?) ?? const {};
    final raw = ((got['page_styles'] as List<dynamic>?) ?? const []).cast<Map<String, dynamic>>();
    final looks = [
      for (final s in raw)
        PageLook(
          font: (s['font'] ?? defaults['font']) as String?,
          color: parseHexColor(s['color']) ?? parseHexColor(defaults['color']),
          background: parseHexColor(s['background']),
        ),
    ];
    final pageStyle = ((got['page_style_of'] as List<dynamic>?) ?? const []).cast<int>();
    return PageLooks._(
      looks.isEmpty ? [PageLook(font: defaults['font'] as String?, color: parseHexColor(defaults['color']))] : looks,
      [for (final s in raw) s['name'] as String],
      pageStyle,
      defaults,
    );
  }

  static final empty = PageLooks._(const [PageLook.plain], const [], const [0], const {});

  /// One look per page style, in the core's order.
  final List<PageLook> styles;

  /// The page styles' names.
  final List<String> names;

  final List<int> _pageStyle;

  /// The document's defaults (`font`, `color`), as JSON.
  final Map<String, dynamic> defaults;

  /// Index of page [page]'s style (0-based pages, counted by page breaks).
  int styleOf(int page) {
    if (_pageStyle.isEmpty) return 0;
    final i = _pageStyle[page.clamp(0, _pageStyle.length - 1)];
    return i.clamp(0, styles.length - 1);
  }

  /// The look of page [page].
  PageLook forPage(int page) => styles[styleOf(page)];

  /// Name of page [page]'s style, if the document has styles.
  String? nameOf(int page) {
    final i = styleOf(page);
    return i < names.length ? names[i] : null;
  }
}
