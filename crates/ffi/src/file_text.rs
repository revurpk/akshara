//! The text of a file, to give it to the AI chat.

use std::path::Path;

use office_calc as calc;
use office_odf::{ooxml, read_file_limited, Element, Limits, OdfError, Package};
use office_writer as writer;

use crate::api::{extension, Doc, Registry};

type R<T> = Result<T, OdfError>;

/// Longest text of one file, in bytes.
const MAX_TEXT: usize = 1 << 20;

/// Reads the text of a document Akshara can open, or of any text file.
pub fn read(path: &str, limits: &Limits) -> R<String> {
    let ext = extension(path);
    let text = match ext.as_str() {
        "odt" | "ott" | "docx" | "docm" | "dotx" | "dotm" | "doc" | "ods" | "ots" | "xlsx" | "xlsm" | "xltx" | "xltm" | "xls" | "odf" | "otf"
        | "odp" | "otp" | "odg" | "otg" => {
            let bytes = read_file_limited(Path::new(path), limits)?;
            document_text(&Registry::load_bytes(&bytes, &ext, limits)?)?
        }
        "pptx" | "pptm" | "potx" | "ppsx" | "ppt" => pptx_text(&read_file_limited(Path::new(path), limits)?, limits)?,
        _ => {
            // Twice as long, for UTF-16.
            let limits = Limits { max_archive_size: 2 * MAX_TEXT as u64, ..limits.clone() };
            decode(&read_file_limited(Path::new(path), &limits)?)?
        }
    };
    if text.len() > MAX_TEXT {
        return Err(too_long());
    }
    if text.trim().is_empty() {
        return Err(OdfError::invalid("the file has no text"));
    }
    Ok(text)
}

fn too_long() -> OdfError {
    OdfError::limit(format!("the file has more than {} KB of text", MAX_TEXT >> 10))
}

fn document_text(doc: &Doc) -> R<String> {
    Ok(match doc {
        Doc::Writer(d) => writer::export::to_markdown_text(d),
        Doc::Calc(wb) => {
            let mut out = String::new();
            for (i, sheet) in wb.sheets().iter().enumerate() {
                let left = MAX_TEXT.saturating_sub(out.len());
                let csv = calc::sheet_to_csv_limited(wb, i, ',', false, left).map_err(|e| match e {
                    OdfError::Limit(_) => too_long(),
                    e => e,
                })?;
                if !csv.is_empty() {
                    out.push_str(&format!("## {}\n\n{csv}\n", sheet.name));
                }
            }
            out
        }
        Doc::Math(f) => f.source.clone(),
        Doc::Draw(d) => d.plain_text(),
    })
}

/// The text of a PowerPoint file, slide by slide.
fn pptx_text(bytes: &[u8], limits: &Limits) -> R<String> {
    ooxml::reject_binary_office(bytes)?;
    let package = Package::read_filtered(bytes, limits, |n| n.starts_with("ppt/slides/slide") && n.ends_with(".xml"))?;
    let number = |n: &str| n.strip_prefix("ppt/slides/slide")?.strip_suffix(".xml")?.parse::<u32>().ok();
    let mut slides: Vec<(u32, String)> = package.entry_names().filter_map(|n| Some((number(n)?, n.to_owned()))).collect();
    slides.sort();
    let mut out = String::new();
    for (i, (_, name)) in slides.iter().enumerate() {
        out.push_str(&format!("## Slide {}\n\n", i + 1));
        paragraphs(&package.require_xml(name, limits)?, &mut out);
        if out.len() > MAX_TEXT {
            return Err(too_long());
        }
    }
    Ok(out)
}

/// Appends the text of each DrawingML paragraph (`a:p` with `a:t` inside) as a
/// line. The depth of the XML is limited when it is parsed.
fn paragraphs(e: &Element, out: &mut String) {
    for child in e.elements() {
        match child.name.as_str() {
            "a:t" => out.push_str(&child.text_content()),
            "a:br" => out.push('\n'),
            "a:p" => {
                paragraphs(child, out);
                out.push('\n');
            }
            _ => paragraphs(child, out),
        }
    }
}

/// Decodes UTF-8, UTF-16 (with a byte order mark) or Latin-1 text, and
/// refuses anything that does not look like text.
fn decode(bytes: &[u8]) -> R<String> {
    let binary = || OdfError::unsupported("this kind of file (only text files and documents that Akshara can open)");
    if bytes.starts_with(b"%PDF") {
        return Err(binary());
    }
    let utf16 = |data: &[u8], unit: fn([u8; 2]) -> u16| {
        let units: Vec<u16> = data.as_chunks::<2>().0.iter().map(|c| unit([c[0], c[1]])).collect();
        String::from_utf16(&units).map_err(|_| binary())
    };
    let text = if let Some(rest) = bytes.strip_prefix(b"\xFF\xFE") {
        utf16(rest, u16::from_le_bytes)?
    } else if let Some(rest) = bytes.strip_prefix(b"\xFE\xFF") {
        utf16(rest, u16::from_be_bytes)?
    } else {
        let bytes = bytes.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(bytes);
        match std::str::from_utf8(bytes) {
            Ok(t) => t.to_owned(),
            Err(_) => bytes.iter().map(|b| char::from(*b)).collect(),
        }
    };
    // Escape sequences (in logs) and form feeds are fine.
    if text.chars().any(|c| c < ' ' && !matches!(c, '\t' | '\n' | '\r' | '\u{c}' | '\u{1b}')) {
        return Err(binary());
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn text_is_decoded_and_other_files_are_refused() {
        assert_eq!(decode("\u{feff}తెలుగు\r\n".as_bytes()).expect("utf-8"), "తెలుగు\r\n");
        assert_eq!(decode(b"\xFF\xFEa\0\x05\x0c").expect("utf-16 le"), "aఅ");
        assert_eq!(decode(b"\xFE\xFF\0a").expect("utf-16 be"), "a");
        assert_eq!(decode(b"caf\xe9").expect("latin-1"), "café");
        for bad in [&b"%PDF-1.7 text"[..], b"\x89PNG\r\n\x1a\n\0\0", b"\xFF\xFE\0\xD8"] {
            assert!(matches!(decode(bad), Err(OdfError::Unsupported(_))), "{bad:?}");
        }
    }

    #[test]
    fn powerpoint_slides_are_read_in_order() {
        let mut package = Package::new("");
        for (n, text) in [(10, "last"), (2, "తెలుగు")] {
            let xml = format!(
                "<p:sld xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\" \
                 xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\">\
                 <a:p><a:r><a:t>one </a:t></a:r><a:r><a:t>{text}</a:t></a:r></a:p></p:sld>"
            );
            package.insert(format!("ppt/slides/slide{n}.xml"), xml).expect("insert");
        }
        let bytes = package.write_plain().expect("write");
        assert_eq!(
            pptx_text(&bytes, &Limits::default()).expect("text"),
            "## Slide 1\n\none తెలుగు\n## Slide 2\n\none last\n"
        );
    }

    #[test]
    fn a_spreadsheet_with_cells_far_apart_is_refused() {
        let mut wb = calc::Workbook::new();
        for row in 0..2000 {
            let cell = calc::CellAddr::parse(&format!("AMJ{}", row + 1)).expect("address");
            wb.set_input(0, cell, "x").expect("input");
        }
        assert!(matches!(document_text(&Doc::Calc(Box::new(wb))), Err(OdfError::Limit(_))));
    }
}
