//! Reads PDF files page by page for the AI chat, as text ([`text`]) or
//! pictures ([`page_png`]), with the pure Rust library
//! [hayro](https://github.com/LaurenzV/hayro). Nothing else is opened: fonts
//! that a file does not contain are replaced by built-in ones.
//!
//! hayro limits nesting and follows no cycles, but it does not limit how
//! large compressed data becomes or how long a page takes, and running out
//! of memory cannot be caught. **Never use this crate in the app itself**, only
//! through the program `akshara-pdf` (`main.rs`), which the app starts for each
//! call and which has a memory limit. If a file is too much for it, only
//! that program ends.
//!
//! The size of the file ([`MAX_FILE`]), of the text and of pictures is limited
//! too. Each call works on a thread with a large stack, and panics become
//! errors.

use hayro::hayro_interpret::font::{Glyph, GlyphRun};
use hayro::hayro_interpret::hayro_cmap::{BfString, WritingMode};
use hayro::hayro_interpret::hayro_syntax::object::{Dict, Name};
use hayro::hayro_interpret::hayro_syntax::{page::Page, LoadPdfError, Pdf};
use hayro::hayro_interpret::{
    interpret_page, BlendMode, ClipPath, Context, Device, DrawMode, DrawProps, Image, ImageDrawProps, InterpreterCache, InterpreterSettings, SoftMask,
};
use hayro::kurbo::{BezPath, Point, Rect, Vec2};
use hayro::vello_cpu::color::palette::css::WHITE;
use hayro::{PixmapSettings, RenderCache, RenderSettings};
use office_odf::{OdfError, Result};

/// Largest file read, in bytes. Scanned books are often larger than 100 MB.
pub const MAX_FILE: u64 = 512 << 20;

/// Longest text of one call, in bytes.
pub const MAX_TEXT: usize = 1 << 20;

/// Longest side of a page picture, in pixels.
pub const MAX_SIDE: u32 = 4096;

const STACK: usize = 64 << 20;

/// The text of some pages.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Text {
    /// How many pages the file has.
    pub count: usize,
    /// The pages that were asked for.
    pub pages: Vec<PageText>,
}

/// The text of a page.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PageText {
    /// The text that is stored in the file; empty for scanned pages.
    pub text: String,
    /// The text may be missing or wrong, so the page should be read from a
    /// picture. This is a guess, see [`Reader::needs_picture`].
    pub unsure: bool,
}

/// How many pages the file has.
pub fn page_count(data: Vec<u8>) -> Result<usize> {
    with_pages(data, |pages| Ok(pages.len()))
}

/// Reads the text of the pages `first` to `last` (from 1; `None` for the
/// last page of the file). Text that is hidden behind a scanned page, as
/// text recognition adds it, counts.
pub fn text(data: Vec<u8>, first: usize, last: Option<usize>) -> Result<Text> {
    with_pages(data, move |pages| {
        let count = pages.len();
        let last = last.unwrap_or(count);
        if first == 0 || first > last || last > count {
            return Err(no_page(count));
        }
        let cache = InterpreterCache::new();
        let mut out = Vec::new();
        let mut left = MAX_TEXT;
        for page in &pages[first - 1..last] {
            let transform = page.initial_transform(true);
            let transform = hayro::kurbo::Affine::new(transform.as_coeffs());
            let (w, h) = page.render_dimensions();
            let bounds = Rect::new(0.0, 0.0, f64::from(w), f64::from(h));
            let mut context = Context::new(transform, bounds, &cache, page.xref(), InterpreterSettings::default());
            let mut device = Reader { max: left, ..Reader::default() };
            interpret_page(page, &mut context, &mut device);
            if device.full {
                return Err(OdfError::limit(format!("the pages have more than {} KB of text", MAX_TEXT >> 10)));
            }
            left -= device.out.len();
            let unsure = device.needs_picture(f64::from(w) * f64::from(h)) || has_legacy_font(page);
            out.push(PageText { text: device.out.trim().to_owned(), unsure });
        }
        Ok(Text { count, pages: out })
    })
}

/// Draws page `number` (from 1) as a PNG picture on white whose longer side
/// has `side` pixels.
pub fn page_png(data: Vec<u8>, number: usize, side: u32) -> Result<Vec<u8>> {
    with_pages(data, move |pages| {
        let page = number.checked_sub(1).and_then(|i| pages.get(i)).ok_or_else(|| no_page(pages.len()))?;
        let (w, h) = page.render_dimensions();
        let scale = side.clamp(16, MAX_SIDE) as f32 / w.max(h);
        // Also false if a size is not a number.
        if !(w * scale >= 1.0 && h * scale >= 1.0) {
            return Err(OdfError::invalid("the page has an unusable size"));
        }
        let pixmap = hayro::render(
            page,
            &RenderCache::new(),
            &InterpreterSettings::default(),
            &RenderSettings::default(),
            &PixmapSettings { x_scale: scale, y_scale: scale, bg_color: WHITE },
        );
        pixmap.into_png().map_err(|e| OdfError::invalid(format!("cannot encode PNG: {e}")))
    })
}

fn no_page(count: usize) -> OdfError {
    OdfError::invalid(format!("no such page; the PDF has {count} pages"))
}

/// Runs `work` on the pages, on a thread with a large stack.
fn with_pages<T: Send>(data: Vec<u8>, work: impl FnOnce(&[Page]) -> Result<T> + Send) -> Result<T> {
    if data.len() as u64 > MAX_FILE {
        return Err(OdfError::limit(format!("PDF files can have at most {} MB", MAX_FILE >> 20)));
    }
    std::thread::scope(|scope| {
        let thread = std::thread::Builder::new().name("pdf".into()).stack_size(STACK).spawn_scoped(scope, move || {
            let pdf = Pdf::new(data).map_err(|e| match e {
                LoadPdfError::Decryption(_) => OdfError::unsupported("password protected PDF files"),
                LoadPdfError::Invalid => OdfError::invalid("this is not a PDF file, or it is damaged"),
            })?;
            work(pdf.pages())
        })?;
        thread.join().unwrap_or_else(|_| Err(OdfError::invalid("this PDF file cannot be read")))
    })
}

/// Collects text in the order it is drawn, which nearly always is the order
/// it is read. PDF files have no lines, and often no spaces either; both are
/// told from the positions.
#[derive(Default)]
struct Reader {
    out: String,
    /// Where the next glyph would follow without a gap, and the text size.
    end: Option<(Point, f64)>,
    /// Where the last text was filled. If its outline is drawn too, the same
    /// text comes again.
    filled: Option<Point>,
    max: usize,
    full: bool,
    /// Characters, without spaces, and how many of them can be seen.
    chars: usize,
    visible: usize,
    /// Characters that are not known or stand for nothing.
    unknown: usize,
    /// Accented letters and signs of Western fonts. They are rare in real
    /// text, but fonts from before Unicode use them for Indian letters.
    western: usize,
    /// The area of all pictures, and whether anything but text is drawn.
    pictures: f64,
    drawn: bool,
}

/// Fonts from before Unicode that show Indian letters for other (often plain
/// English) ones, as they start without spaces and signs in small letters.
const LEGACY_FONTS: &[&str] = &[
    "krutidev", "devlys", "chanakya", "walkmanchanakya", "shivaji0", "shusha", "susha", "dvtt", "dvbtt", "tltt", "kntt", "mltt", "bntt", "gjtt",
    "shreedev0", "shreetel", "shreekan", "shreemal", "shreetam", "shreeban", "shreeori", "shreeguj", "akruti", "bamini", "sutonny", "nudi0",
    "brhkannada", "brhdevanagari", "brhtelugu", "brhmalayalam", "brhtamil",
];

fn is_legacy_font(name: &str) -> bool {
    // Parts of fonts are called "ABCDEF+Name".
    let name = name.split_once('+').map_or(name, |(_, name)| name);
    let name: String = name.chars().filter(char::is_ascii_alphanumeric).collect::<String>().to_ascii_lowercase();
    LEGACY_FONTS.iter().any(|font| name.starts_with(font))
}

/// Whether one of the fonts that the page lists is a legacy font.
fn has_legacy_font(page: &Page) -> bool {
    let fonts = &page.resources().fonts;
    fonts.keys().any(|key| {
        let name = fonts.get::<Dict>(&*key).and_then(|font| font.get::<Name>("BaseFont"));
        name.is_some_and(|name| is_legacy_font(&String::from_utf8_lossy(&name)))
    })
}

impl Reader {
    /// Guesses whether the text is missing or wrong, for a page with `area`:
    ///
    /// * many characters are unknown or look like a legacy font;
    /// * there is almost no text, but something is drawn (a scan, or letters
    ///   as shapes);
    /// * there is little text, but pictures cover half of the page (a scan
    ///   with a page number, for example).
    ///
    /// Text that cannot be seen comes from text recognition of unknown
    /// quality, so it does not count.
    fn needs_picture(&self, area: f64) -> bool {
        self.unknown * 10 > self.chars
            || self.western * 4 > self.chars
            || self.drawn && self.visible < 50
            || self.pictures >= area * 0.5 && self.visible < 200
    }

    fn count(&mut self, text: &str, visible: bool) {
        for c in text.chars().filter(|c| !c.is_whitespace()) {
            self.chars += 1;
            self.visible += usize::from(visible);
            self.unknown += usize::from(c.is_control() || matches!(c, '\u{fffd}' | '\u{e000}'..='\u{f8ff}'));
            self.western += usize::from(matches!(c, '\u{a1}'..='\u{ff}' | '\u{152}'..='\u{192}' | '\u{2c6}'..='\u{2dc}' | '†' | '‡' | '‰' | '‹' | '›' | '™'));
        }
    }

    fn add(&mut self, text: &str, start: Point, advance: Vec2, size: f64) {
        if let Some((end, last)) = self.end {
            let size = size.max(last);
            // Along and across the direction of the text.
            let along = if advance.hypot() > 0.0 { advance.normalize() } else { Vec2::new(1.0, 0.0) };
            let gap = start - end;
            let (forward, across) = (gap.dot(along), gap.cross(along).abs());
            if across > size * 0.5 || forward < -size * 2.0 {
                if !self.out.ends_with('\n') {
                    self.out.push('\n');
                }
            } else if forward > size * 0.2 && !self.out.ends_with(char::is_whitespace) && !text.starts_with(char::is_whitespace) {
                self.out.push(' ');
            }
        }
        self.end = Some((start + advance, size));
        self.out.extend(text.chars().filter(|c| !c.is_control()));
        self.full |= self.out.len() > self.max;
    }
}

impl<'a> Device<'a> for Reader {
    fn draw_glyph_run(&mut self, run: &GlyphRun<'_, 'a>, props: DrawProps<'a>, mode: &DrawMode) {
        let first = run.glyphs().first().map(|g| props.transform * g.transform() * Point::ZERO);
        let filled = std::mem::replace(&mut self.filled, first.filter(|_| matches!(mode, DrawMode::Fill(_))));
        if matches!(mode, DrawMode::Stroke(_)) && filled.is_some() && filled == first {
            return;
        }
        let vertical = matches!(run.writing_mode(), WritingMode::Vertical);
        for glyph in run.glyphs() {
            if self.full {
                return;
            }
            let Some(text) = glyph.as_unicode() else {
                self.chars += 1;
                self.unknown += 1;
                continue;
            };
            let text = match text {
                BfString::Char(c) => c.to_string(),
                BfString::String(s) => s,
            };
            self.count(&text, !matches!(mode, DrawMode::Invisible));
            // Glyphs are 1000 units high.
            let place = props.transform * glyph.transform();
            let width = match &**glyph {
                Glyph::Outline(g) => g.advance_width(),
                Glyph::Type3(g) => g.advance_width(),
            };
            let next = if vertical { Point::new(0.0, -1000.0) } else { Point::new(f64::from(width.unwrap_or(500.0)), 0.0) };
            let start = place * Point::ZERO;
            let advance = place * next - start;
            let size = (place * Point::new(0.0, 1000.0) - start).hypot();
            if [start.x, start.y, advance.x, advance.y, size].iter().all(|v| v.is_finite()) {
                self.add(&text, start, advance, size);
            }
        }
    }
    fn draw_path(&mut self, _: &BezPath, _: DrawProps<'a>, _: &DrawMode) {
        self.drawn = true;
    }
    fn push_clip_path(&mut self, _: &ClipPath) {}
    fn push_transparency_group(&mut self, _: f32, _: Option<SoftMask<'a>>, _: BlendMode) {}
    fn draw_image(&mut self, image: Image<'a, '_>, props: ImageDrawProps<'a>) {
        self.drawn = true;
        // A pixel is one unit. Scans can have many strips, so areas add up.
        let area = props.transform.determinant().abs() * f64::from(image.width()) * f64::from(image.height());
        if area.is_finite() {
            self.pictures += area;
        }
    }
    fn pop_clip(&mut self) {}
    fn pop_transparency_group(&mut self) {}
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A PDF with these page contents, which can use the font F1 and the
    /// form X, and `extra` objects (from number 100).
    fn pdf(pages: &[&str], extra: &str) -> Vec<u8> {
        let kids: String = (0..pages.len()).map(|i| format!("{} 0 R ", 10 + 2 * i)).collect();
        let mut out = format!(
            "%PDF-1.7\n1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj\n\
             2 0 obj <</Type/Pages/Kids[{kids}]/Count {}/MediaBox[0 0 300 600]/Resources<</Font<</F1 3 0 R>>/XObject<</X 100 0 R>>>>>> endobj\n\
             3 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>> endobj\n",
            pages.len()
        );
        for (i, content) in pages.iter().enumerate() {
            let n = 10 + 2 * i;
            out += &format!("{n} 0 obj <</Type/Page/Parent 2 0 R/Contents {} 0 R>> endobj\n", n + 1);
            out += &format!("{} 0 obj <</Length {}>> stream\n{content}\nendstream endobj\n", n + 1, content.len());
        }
        out += extra;
        out += "trailer <</Root 1 0 R>>\n%%EOF\n";
        out.into_bytes()
    }

    fn read(content: &str) -> String {
        text(pdf(&[content], ""), 1, None).expect("text").pages.remove(0).text
    }

    fn unsure(content: &str, extra: &str) -> bool {
        text(pdf(&[content], extra), 1, None).expect("text").pages[0].unsure
    }

    #[test]
    fn pages_that_should_be_read_from_a_picture_are_found() {
        let words = |n: usize, mode: u8| format!("BT {mode} Tr /F1 12 Tf 20 500 Td ({}) Tj ET ", "word ".repeat(n));
        let image = "100 0 obj <</Type/XObject/Subtype/Image/Width 2/Height 2/BitsPerComponent 8/ColorSpace/DeviceGray/Length 4>> stream\nabcd\nendstream endobj\n";
        let (scan, logo) = ("q 300 0 0 600 0 0 cm /X Do Q ", "q 30 0 0 30 0 0 cm /X Do Q ");
        for (content, expected) in [
            (String::new(), false),
            (words(1, 0), false), // a short page without anything else
            (words(5, 0) + "0 0 300 600 re f", true),
            (words(100, 0) + "0 0 300 600 re f", false),
            (scan.into(), true),
            (scan.to_owned() + &words(1, 0), true),    // a page number
            (scan.to_owned() + &words(100, 3), true),  // hidden text recognition
            (scan.to_owned() + &words(100, 0), false), // a background
            (logo.to_owned() + &words(20, 0), false),
            // Two strips of half a scan each.
            ("q 300 0 0 160 0 0 cm /X Do Q q 300 0 0 160 0 300 cm /X Do Q ".to_owned() + &words(20, 0), true),
            ("BT /F1 12 Tf (caf\\351 d\\351j\\340 vu, and so on) Tj ET".into(), false),
            ("BT /F1 12 Tf (\\300\\341\\362 \\345a\\366\\377 \\370b) Tj ET".into(), true),
        ] {
            assert_eq!(unsure(&content, image), expected, "{content}");
        }
    }

    #[test]
    fn legacy_fonts_are_known() {
        for name in ["KrutiDev010", "ABCDEF+Kruti-Dev-010", "DevLys 010", "ML-TTKarthika", "SHREE-TEL-0900", "DV-TTYogesh"] {
            assert!(is_legacy_font(name), "{name}");
        }
        for name in ["Helvetica", "NotoSansDevanagari", "Shree Devanagari 714", "Mangal", "Nirmala UI", "ABCDEF+Gautami"] {
            assert!(!is_legacy_font(name), "{name}");
        }
        let file = String::from_utf8(pdf(&["BT /F1 12 Tf (vkidk) Tj ET"], "")).expect("ascii").replace("/BaseFont/Helvetica", "/BaseFont/ABCDEF+KrutiDev010");
        let page = text(file.into_bytes(), 1, None).expect("text").pages.remove(0);
        assert_eq!(page, PageText { text: "vkidk".into(), unsure: true });
    }

    #[test]
    fn lines_and_spaces_come_from_the_positions() {
        assert_eq!(read("BT /F1 12 Tf 20 500 Td (Hello world) Tj 0 -14 Td (second line) Tj ET"), "Hello world\nsecond line");
        // No space characters, only a gap; small gaps are kerning.
        assert_eq!(read("BT /F1 12 Tf 20 500 Td [(Hel) 40 (lo) -400 (world)] TJ ET"), "Hello world");
        assert_eq!(read("BT /F1 1 Tf 12 0 0 12 20 500 Tm (caf\\351) Tj ET"), "café");
        assert_eq!(read("q 0 1 -1 0 300 0 cm BT /F1 12 Tf 20 100 Td (turned) Tj (text) Tj ET Q"), "turnedtext");
    }

    #[test]
    fn text_is_read_once_also_if_it_is_hidden_or_outlined() {
        assert_eq!(read("BT /F1 12 Tf 2 Tr 20 500 Td (Title) Tj ET"), "Title");
        assert_eq!(read("BT /F1 12 Tf 3 Tr 20 500 Td (recognised) Tj ET"), "recognised");
    }

    #[test]
    fn pages_can_be_chosen() {
        let page = |n| format!("BT /F1 12 Tf 20 500 Td (page {n}) Tj ET");
        let file = pdf(&[&page(1), "0 0 100 100 re f", &page(3)], "");
        let all = text(file.clone(), 1, None).expect("text");
        assert_eq!(page_count(file.clone()).expect("count"), 3);
        let page = |text: &str, unsure| PageText { text: text.into(), unsure };
        assert_eq!((all.count, all.pages), (3, vec![page("page 1", false), page("", true), page("page 3", false)]));
        assert_eq!(text(file.clone(), 3, Some(3)).expect("text").pages, [page("page 3", false)]);
        for (first, last) in [(0, None), (4, None), (2, Some(1)), (1, Some(4))] {
            assert!(matches!(text(file.clone(), first, last), Err(OdfError::Invalid(_))), "{first} {last:?}");
        }
        assert!(page_png(file.clone(), 0, 100).is_err() && page_png(file, 4, 100).is_err());
    }

    #[test]
    fn pages_are_drawn() {
        let file = pdf(&["1 0 0 rg 0 0 300 600 re f"], "");
        let png = page_png(file.clone(), 1, 200).expect("png");
        assert!(png.starts_with(b"\x89PNG"));
        let size = |png: &[u8], at| u32::from_be_bytes([png[at], png[at + 1], png[at + 2], png[at + 3]]);
        assert_eq!((size(&png, 16), size(&png, 20)), (100, 200));
        assert_eq!(size(&page_png(file, 1, u32::MAX).expect("png"), 20), MAX_SIDE);
    }

    #[test]
    fn pages_of_absurd_shape_are_refused() {
        let file = String::from_utf8(pdf(&[""], "")).expect("ascii").replace("[0 0 300 600]", "[0 0 1 90000000]");
        assert!(page_png(file.into_bytes(), 1, 1000).is_err());
    }

    #[test]
    fn damaged_and_protected_files_are_errors() {
        for bad in [&b""[..], b"%PDF-1.7", b"hello"] {
            assert!(matches!(text(bad.to_vec(), 1, None), Err(OdfError::Invalid(_))));
        }
        assert!(matches!(text(vec![0; MAX_FILE as usize + 1], 1, None), Err(OdfError::Limit(_))));
        let file = pdf(&["BT /F1 12 Tf 20 500 Td (cut) Tj ET"], "");
        // Needs a real cross-reference table, or else the file is repaired
        // and read without its trailer.
        let mut protected = String::from_utf8(file.clone()).expect("ascii");
        protected.truncate(protected.find("trailer").expect("trailer"));
        let start = protected.len();
        let offsets = [1, 2, 3, 10, 11].map(|n| (n, protected.find(&format!("\n{n} 0 obj")).expect("object") + 1));
        protected += "xref\n";
        for (n, offset) in offsets {
            protected += &format!("{n} 1\n{offset:010} 00000 n \n");
        }
        protected += &format!("trailer <</Size 12/Root 1 0 R/ID[<00><00>]/Encrypt<</Filter/Other/V 9>>>>\nstartxref\n{start}\n%%EOF\n");
        assert!(matches!(text(protected.into_bytes(), 1, None), Err(OdfError::Unsupported(_))));
        for len in (0..file.len()).step_by(13) {
            let _ = text(file[..len].to_vec(), 1, None);
        }
        for i in (0..file.len()).step_by(37) {
            let mut changed = file.clone();
            changed[i] ^= 0x15;
            let _ = text(changed.clone(), 1, None);
            let _ = page_png(changed, 1, 64);
        }
    }

    #[test]
    fn cycles_and_deep_nesting_end() {
        let form = "100 0 obj <</Type/XObject/Subtype/Form/BBox[0 0 300 600]/Resources<</XObject<</X 100 0 R>>>>/Length 4>> stream\n/X Do\nendstream endobj\n";
        let file = pdf(&["/X Do"], form);
        assert_eq!(text(file.clone(), 1, None).expect("text").pages[0].text, "");
        page_png(file, 1, 64).expect("png");
        for (open, close) in [("[", "]"), ("<</A ", ">>"), ("q ", "Q "), ("(", ")")] {
            let content = format!("{}{}", open.repeat(5_000), close.repeat(5_000));
            let file = pdf(&[&content], &format!("100 0 obj {content} endobj\n"));
            let _ = text(file.clone(), 1, None);
            let _ = page_png(file, 1, 64);
        }
    }

    #[test]
    fn too_much_text_is_refused() {
        let content = format!("BT /F1 12 Tf ({}) Tj ET", "x".repeat(MAX_TEXT + 1));
        assert!(matches!(text(pdf(&[&content], ""), 1, None), Err(OdfError::Limit(_))));
    }
}
