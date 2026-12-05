// Bundled fonts (Google Noto, SIL Open Font License 1.1; see
// assets/fonts/OFL.txt). Bundling them means Indic scripts and maths render
// identically everywhere, with no network access and no system font needed.

/// Fallback chain covering the supported Indic scripts and maths symbols.
const indicFallback = <String>[
  'NotoSansDevanagari', // Hindi, Sanskrit, Marathi, Nepali...
  'NotoSansBengali', // Bengali, Assamese
  'NotoSansOriya', // Odia
  'NotoSansTelugu',
  'NotoSansTamil',
  'NotoSansKannada',
  'NotoSansMalayalam',
  'NotoSansMath',
];

/// User interface font.
const uiFont = 'NotoSans';

/// Document body font (Writer pages, Math formulas).
const docFont = 'NotoSerif';

/// Document fallback: serif Devanagari first (better for Sanskrit and
/// Hindi body text), then the sans families.
const docFallback = <String>['NotoSerifDevanagari', ...indicFallback];

/// Monospaced font for code and formula sources.
const monoFont = 'NotoSansMono';

/// Fonts offered for document text: the bundled families, by the names
/// documents store (which other office suites know too), with the
/// family name they are registered under here.
const documentFonts = <(String, String)>[
  ('Noto Serif', 'NotoSerif'),
  ('Noto Sans', 'NotoSans'),
  ('Noto Sans Mono', 'NotoSansMono'),
  ('Noto Serif Devanagari', 'NotoSerifDevanagari'),
  ('Noto Sans Devanagari', 'NotoSansDevanagari'),
  ('Noto Sans Bengali', 'NotoSansBengali'),
  ('Noto Sans Oriya', 'NotoSansOriya'),
  ('Noto Sans Telugu', 'NotoSansTelugu'),
  ('Noto Sans Tamil', 'NotoSansTamil'),
  ('Noto Sans Kannada', 'NotoSansKannada'),
  ('Noto Sans Malayalam', 'NotoSansMalayalam'),
];

/// The family to draw a document font with: a bundled one, or the name
/// itself, which desktop systems resolve against their installed fonts.
String fontFamilyOf(String name) {
  for (final (stored, family) in documentFonts) {
    if (stored == name || family == name) return family;
  }
  return name;
}

/// Fallback for a chosen font: the document font first (in case the font
/// is not installed or lacks Latin letters), then the Indic families.
const namedFontFallback = <String>[docFont, ...docFallback];
