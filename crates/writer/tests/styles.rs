//! Fonts at every scope (text, document default, page style) and page
//! styles with their own fonts and colours: editing, undo and file formats.

use office_odf::Rgb;
use office_writer::{
    export, load_docx, load_odt, save_docx, save_odt, AttrPatch, Block, Document, Insert, PageStyle, ParaRef, Paragraph, Pos,
    RangeFormat, TextDefaults,
};

fn font_patch(font: Option<&str>) -> AttrPatch {
    AttrPatch { font: Some(font.map(str::to_owned)), ..Default::default() }
}

/// Three pages: "one", break, "two", break to "Cover", "three".
fn styled_doc() -> Document {
    let mut doc = Document::from_blocks(vec![
        Block::Paragraph(Paragraph::plain("one")),
        Block::page_break(),
        Block::Paragraph(Paragraph::plain("two")),
        Block::page_break(),
        Block::Paragraph(Paragraph::plain("three")),
    ]);
    let cover = PageStyle {
        name: "Cover".into(),
        font: Some("Noto Sans".into()),
        color: Some(Rgb(0x1F, 0x5F, 0xBF)),
        background: Some(Rgb(0xFF, 0xF4, 0xD6)),
    };
    doc.put_page_style(None, cover).expect("add style");
    doc.set_page_style_at(2, "Cover").expect("apply style");
    doc
}

#[test]
fn text_font_is_set_cleaned_and_reset() {
    let mut doc = Document::new();
    let p = ParaRef::top(0);
    doc.set_text(p, "Hello world").unwrap();
    doc.apply_attrs(p, 0, 5, &font_patch(Some("  Noto 'Sans'  "))).unwrap();
    let runs = &doc.paragraph(p).unwrap().runs;
    assert_eq!(runs[0].attrs.font.as_deref(), Some("Noto Sans"));
    assert_eq!(runs[1].attrs.font, None);
    // Only quotes and control characters: nothing left, so no font.
    doc.apply_attrs(p, 0, 5, &font_patch(Some("'\"\u{7}"))).unwrap();
    assert_eq!(doc.paragraph(p).unwrap().runs.len(), 1);
    doc.apply_attrs(p, 0, 11, &font_patch(Some(&"x".repeat(500)))).unwrap();
    assert_eq!(doc.paragraph(p).unwrap().runs[0].attrs.font.as_ref().unwrap().chars().count(), 100);
}

#[test]
fn whole_paragraphs_take_the_font_through_a_range() {
    let mut doc = Document::from_blocks(vec![Block::Paragraph(Paragraph::plain("first")), Block::Paragraph(Paragraph::plain("second"))]);
    let format = RangeFormat { attrs: Some(font_patch(Some("Noto Serif Devanagari"))), ..Default::default() };
    doc.format_range(Pos::new(ParaRef::top(0), 0), Pos::new(ParaRef::top(1), 6), &format).unwrap();
    for b in 0..2 {
        let p = doc.paragraph(ParaRef::top(b)).unwrap();
        assert!(p.runs.iter().all(|r| r.attrs.font.as_deref() == Some("Noto Serif Devanagari")));
    }
}

#[test]
fn document_defaults_are_one_undo_step() {
    let mut doc = Document::new();
    doc.set_defaults(TextDefaults { font: Some("Noto Sans".into()), color: Some(Rgb(0x33, 0x33, 0x33)) }).unwrap();
    assert_eq!(doc.defaults().font.as_deref(), Some("Noto Sans"));
    assert!(doc.undo());
    assert_eq!(doc.defaults(), &TextDefaults::default());
}

#[test]
fn page_styles_apply_to_pages_and_follow_renames() {
    let mut doc = styled_doc();
    assert_eq!(doc.page_styles().len(), 2);
    assert_eq!(doc.page_styles()[0].name, "Default");
    assert_eq!(doc.page_style_indices(), vec![0, 0, 1]);
    let per_block: Vec<&str> = doc.block_page_styles().iter().map(|s| s.name.as_str()).collect();
    assert_eq!(per_block, ["Default", "Default", "Default", "Cover", "Cover"]);

    // The first page has a style of its own.
    doc.set_page_style_at(0, "Cover").unwrap();
    assert_eq!(doc.page_style_indices(), vec![1, 1, 1]);

    // Renaming updates the pages that use it; names stay unique.
    let mut renamed = doc.page_styles()[1].clone();
    renamed.name = "Title page".into();
    doc.put_page_style(Some("Cover"), renamed).unwrap();
    assert_eq!(doc.first_page_style(), Some("Title page"));
    assert!(matches!(&doc.blocks()[3], Block::PageBreak { style: Some(s) } if s == "Title page"));
    assert!(doc.put_page_style(None, PageStyle::named("Title page")).is_err());
    assert!(doc.put_page_style(None, PageStyle::named("  ")).is_err());
    assert!(doc.set_page_style_at(9, "Default").is_err());
    assert!(doc.set_page_style_at(1, "Nope").is_err());

    // The first style stays; removing another gives its pages the first.
    assert!(doc.remove_page_style("Default").is_err());
    doc.remove_page_style("Title page").unwrap();
    assert_eq!(doc.first_page_style(), None);
    assert_eq!(doc.page_style_indices(), vec![0, 0, 0]);

    // Every change was one undo step.
    assert!(doc.undo());
    assert_eq!(doc.page_style_indices(), vec![1, 1, 1]);
    assert!(doc.undo());
    assert_eq!(doc.page_styles()[1].name, "Cover");
}

#[test]
fn page_style_resolution_fills_only_what_text_leaves_unset() {
    let style = PageStyle { name: "S".into(), font: Some("Noto Sans".into()), color: Some(Rgb(1, 2, 3)), background: None };
    let defaults = TextDefaults { font: Some("Noto Serif".into()), color: Some(Rgb(9, 9, 9)) };
    let plain = style.resolve(&defaults, &Default::default());
    assert_eq!((plain.font.as_deref(), plain.color), (Some("Noto Sans"), Some(Rgb(1, 2, 3))));
    let own = office_writer::TextAttrs { font: Some("Own".into()), color: Some(Rgb(4, 5, 6)), ..Default::default() };
    assert_eq!(style.resolve(&defaults, &own), own);
    let bare = PageStyle::named("B").resolve(&defaults, &Default::default());
    assert_eq!((bare.font.as_deref(), bare.color), (Some("Noto Serif"), Some(Rgb(9, 9, 9))));
}

#[test]
fn pasted_breaks_to_unknown_styles_keep_the_current_style() {
    let source = styled_doc();
    let fragment = source.copy_range(Pos::new(ParaRef::top(2), 0), Pos::new(ParaRef::top(4), 5)).unwrap();
    let mut target = Document::new();
    target.replace_range(Pos::new(ParaRef::top(0), 0), Pos::new(ParaRef::top(0), 0), Insert::Fragment(&fragment)).unwrap();
    assert!(target.blocks().iter().any(|b| matches!(b, Block::PageBreak { .. })));
    assert!(target.blocks().iter().all(|b| !matches!(b, Block::PageBreak { style: Some(_) })));
}

#[test]
fn odt_keeps_fonts_defaults_and_page_styles() {
    let mut doc = styled_doc();
    doc.set_page_style_at(0, "Cover").unwrap();
    doc.set_page_style_at(1, "Default").unwrap();
    doc.apply_attrs(ParaRef::top(0), 0, 3, &font_patch(Some("Noto Sans Tamil"))).unwrap();
    doc.set_defaults(TextDefaults { font: Some("Noto Serif".into()), color: Some(Rgb(0x20, 0x20, 0x20)) }).unwrap();
    doc.set_header(true).unwrap();
    doc.set_text(ParaRef::header(0), "Head").unwrap();

    let bytes = save_odt(&doc).unwrap();
    let back = load_odt(&bytes, &Default::default()).unwrap();
    assert_eq!(back.blocks(), doc.blocks());
    assert_eq!(back.page_styles(), doc.page_styles());
    assert_eq!(back.first_page_style(), Some("Cover"));
    assert_eq!(back.defaults(), doc.defaults());
    assert_eq!(back.header()[0].text(), "Head");
    assert_eq!(back.page_style_indices(), vec![1, 0, 1]);
}

#[test]
fn odt_without_choices_has_no_default_font_or_extra_styles() {
    let doc = Document::from_blocks(vec![Block::Paragraph(Paragraph::plain("a"))]);
    let back = load_odt(&save_odt(&doc).unwrap(), &Default::default()).unwrap();
    assert_eq!(back.defaults(), &TextDefaults::default());
    assert_eq!(back.page_styles(), &[PageStyle::named("Default")]);
    assert_eq!(back.first_page_style(), None);
}

#[test]
fn docx_keeps_fonts_and_bakes_page_styles_into_text() {
    let mut doc = styled_doc();
    doc.apply_attrs(ParaRef::top(0), 0, 3, &font_patch(Some("Noto Sans Telugu"))).unwrap();
    doc.set_defaults(TextDefaults { font: Some("Noto Serif".into()), color: None }).unwrap();
    let back = load_docx(&save_docx(&doc).unwrap(), &Default::default()).unwrap();
    assert_eq!(back.defaults().font.as_deref(), Some("Noto Serif"));
    let run = |b: usize| back.paragraph(ParaRef::top(b)).unwrap().runs[0].attrs.clone();
    assert_eq!(run(0).font.as_deref(), Some("Noto Sans Telugu"));
    assert_eq!(run(2).font, None);
    // Word has no page styles: the Cover page's font and colour are on its text.
    assert_eq!(run(4).font.as_deref(), Some("Noto Sans"));
    assert_eq!(run(4).color, Some(Rgb(0x1F, 0x5F, 0xBF)));
}

#[test]
fn html_shows_fonts_and_page_styles() {
    let mut doc = styled_doc();
    doc.apply_attrs(ParaRef::top(0), 0, 3, &font_patch(Some("Noto Sans Kannada"))).unwrap();
    doc.set_defaults(TextDefaults { font: Some("Noto Serif".into()), color: None }).unwrap();
    let html = export::to_html(&doc);
    assert!(html.contains("font-family:'Noto Sans Kannada',serif"), "{html}");
    assert!(html.contains("max-width:48em;margin:2em auto;line-height:1.4;font-family:'Noto Serif',serif"), "{html}");
    assert!(html.contains("<div style=\"font-family:'Noto Sans',serif;color:#1f5fbf;background-color:#fff4d6"), "{html}");
    assert_eq!(html.matches("<div").count(), html.matches("</div>").count());
}

#[test]
fn font_names_cannot_break_out_of_css_or_xml() {
    let mut doc = Document::new();
    let p = ParaRef::top(0);
    doc.set_text(p, "x").unwrap();
    let evil = "Evil\\', serif; } body { background: url(x) } <script>\\";
    doc.apply_attrs(p, 0, 1, &font_patch(Some(evil))).unwrap();
    doc.set_defaults(TextDefaults { font: Some(evil.into()), color: None }).unwrap();
    let font = doc.paragraph(p).unwrap().runs[0].attrs.font.clone().unwrap();
    assert!(!font.contains(['\\', '\'', '"', ';', ',', '<', '>', '{', '}']), "{font}");
    assert_eq!(doc.defaults().font.as_deref(), Some(font.as_str()));
    let html = export::to_html(&doc);
    assert!(!html.contains("<script"), "{html}");
    assert_eq!(html.matches("font-family:'").count(), html.matches("',serif").count());
    // Saved and loaded again, the name is the same.
    let back = load_odt(&save_odt(&doc).unwrap(), &Default::default()).unwrap();
    assert_eq!(back.paragraph(p).unwrap().runs[0].attrs.font.as_deref(), Some(font.as_str()));
}
