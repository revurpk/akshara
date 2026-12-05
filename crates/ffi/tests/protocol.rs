//! End-to-end tests of the JSON protocol, through the C ABI functions.

use akshara::{akshara_alloc, akshara_call, akshara_free};
use serde_json::{json, Value};

/// Sends a request through the raw C ABI, exactly as Dart does.
fn call(req: Value) -> Value {
    let bytes = req.to_string().into_bytes();
    let buf = akshara_alloc(bytes.len());
    assert!(!buf.is_null());
    let mut out_len = 0usize;
    #[allow(unsafe_code)]
    let response = unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf, bytes.len());
        let out = akshara_call(buf, bytes.len(), &mut out_len);
        akshara_free(buf, bytes.len());
        let response = std::slice::from_raw_parts(out, out_len).to_vec();
        akshara_free(out, out_len);
        response
    };
    serde_json::from_slice(&response).expect("response is JSON")
}

fn ok(req: Value) -> Value {
    let resp = call(req.clone());
    assert_eq!(resp["ok"], json!(true), "request {req} failed: {resp}");
    resp["result"].clone()
}

fn err_kind(req: Value) -> String {
    let resp = call(req);
    assert_eq!(resp["ok"], json!(false), "expected an error: {resp}");
    resp["error"]["kind"].as_str().expect("kind").to_owned()
}

fn temp(name: &str) -> String {
    let dir = std::env::temp_dir().join(format!("akshara-ffi-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("mkdir");
    dir.join(name).to_string_lossy().into_owned()
}

#[test]
fn malformed_requests_are_errors_not_crashes() {
    assert_eq!(err_kind(json!("not an object")), "invalid");
    assert_eq!(err_kind(json!({})), "invalid");
    assert_eq!(err_kind(json!({"op": "nope"})), "invalid");
    assert_eq!(err_kind(json!({"op": "info", "doc": 999_999})), "invalid");
    assert_eq!(err_kind(json!({"op": "new", "kind": "keynote"})), "invalid");
    let mut out_len = 0usize;
    #[allow(unsafe_code)]
    unsafe {
        let out = akshara_call(b"{garbage".as_ptr(), 8, &mut out_len);
        let text = String::from_utf8(std::slice::from_raw_parts(out, out_len).to_vec()).expect("utf8");
        assert!(text.contains("\"ok\":false"));
        akshara_free(out, out_len);
        let out = akshara_call(std::ptr::null(), 0, &mut out_len);
        akshara_free(out, out_len);
        assert!(akshara_call(std::ptr::null(), 0, std::ptr::null_mut()).is_null());
        akshara_free(std::ptr::null_mut(), 10);
    }
    assert!(akshara_alloc(0).is_null());
    assert!(akshara_alloc(usize::MAX).is_null());
    assert_eq!(ok(json!({"op": "version"}))["name"], json!("Akshara"));
}

#[test]
fn calc_session() {
    let doc = ok(json!({"op": "new", "kind": "calc"}))["doc"].clone();
    ok(json!({"op": "calc.set_input", "doc": doc, "sheet": 0, "cell": "A1", "text": "2"}));
    ok(json!({"op": "calc.paste", "doc": doc, "sheet": 0, "cell": "A2", "rows": "3\t4\n=A1+A2\tx\n"}));
    let cell = ok(json!({"op": "calc.cell", "doc": doc, "sheet": 0, "cell": "A3"}));
    assert_eq!(cell["display"], json!("5"));
    assert_eq!(cell["input"], json!("=A1+A2"));
    ok(json!({"op": "calc.style", "doc": doc, "sheet": 0, "range": "A1:A3",
              "patch": {"bold": true, "background": "#ff0000", "format": {"kind": "number", "decimals": 2}}}));
    let view = ok(json!({"op": "calc.view", "doc": doc, "sheet": 0, "row": 0, "col": 0, "rows": 10, "cols": 5}));
    let cells = view["cells"].as_array().expect("cells");
    assert_eq!(cells.len(), 5);
    assert_eq!(cells[0]["t"], json!("2.00"));
    let style_id = cells[0]["s"].as_u64().expect("style").to_string();
    assert_eq!(view["styles"][&style_id]["bold"], json!(true));
    assert_eq!(view["styles"][&style_id]["background"], json!("#ff0000"));
    assert_eq!(view["used"], json!({"rows": 3, "cols": 2}));

    ok(json!({"op": "calc.insert", "doc": doc, "sheet": 0, "axis": "row", "at": 0, "count": 1}));
    assert_eq!(ok(json!({"op": "calc.cell", "doc": doc, "sheet": 0, "cell": "A4"}))["input"], json!("=A2+A3"));
    assert_eq!(ok(json!({"op": "undo", "doc": doc})), json!(true));
    assert_eq!(ok(json!({"op": "calc.copy_text", "doc": doc, "sheet": 0, "range": "A1:B2"})), json!("2.00\t\n3.00\t4\n"));
    let sheet = ok(json!({"op": "calc.add_sheet", "doc": doc, "name": "Data"}));
    assert_eq!(sheet, json!(1));
    ok(json!({"op": "calc.rename_sheet", "doc": doc, "sheet": 1, "name": "Numbers"}));
    assert_eq!(ok(json!({"op": "calc.sheets", "doc": doc}))[1]["name"], json!("Numbers"));
    assert!(ok(json!({"op": "calc.functions"})).as_array().expect("names").len() > 100);

    assert_eq!(err_kind(json!({"op": "calc.set_input", "doc": doc, "sheet": 0, "cell": "ZZZZ1", "text": "x"})), "invalid");
    assert_eq!(err_kind(json!({"op": "calc.style", "doc": doc, "sheet": 0, "range": "A1:AMJ1048576", "patch": {"bold": true}})), "limit");
    assert_eq!(err_kind(json!({"op": "writer.get", "doc": doc})), "invalid");

    let path = temp("book.ods");
    let info = ok(json!({"op": "save", "doc": doc, "path": path}));
    assert_eq!(info["modified"], json!(false));
    let reopened = ok(json!({"op": "open", "path": path}));
    assert_eq!(reopened["kind"], json!("calc"));
    assert_eq!(ok(json!({"op": "calc.cell", "doc": reopened["doc"], "sheet": 0, "cell": "A3"}))["display"], json!("5.00"));
    let csv = temp("book.csv");
    ok(json!({"op": "save", "doc": doc, "path": csv}));
    assert_eq!(std::fs::read_to_string(&csv).expect("csv"), "2.00\n3.00,4\n5.00,x\n");
    assert_eq!(err_kind(json!({"op": "save", "doc": doc, "path": temp("book.odt")})), "unsupported");
    assert_eq!(ok(json!({"op": "close", "doc": doc})), json!(true));
    assert_eq!(ok(json!({"op": "close", "doc": doc})), json!(false));
}

#[test]
fn writer_session() {
    let doc = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    let p0 = json!({"block": 0});
    ok(json!({"op": "writer.set_text", "doc": doc, "para": p0, "text": "Hello world"}));
    ok(json!({"op": "writer.attrs", "doc": doc, "para": p0, "start": 6, "end": 11, "patch": {"bold": true, "color": "#336699"}}));
    let p1 = ok(json!({"op": "writer.split", "doc": doc, "para": p0, "at": 5}));
    assert_eq!(p1, json!({"block": 1}));
    ok(json!({"op": "writer.kind", "doc": doc, "para": p0, "kind": {"kind": "heading", "level": 2}}));
    ok(json!({"op": "writer.insert_table", "doc": doc, "at": 2, "rows": 2, "cols": 2}));
    ok(json!({"op": "writer.set_text", "doc": doc, "para": {"block": 2, "cell": [1, 1, 0]}, "text": "cell"}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    let blocks = got["blocks"].as_array().expect("blocks");
    assert_eq!(blocks[0]["type"], json!("paragraph"));
    assert_eq!(blocks[0]["kind"], json!("heading"));
    assert_eq!(blocks[0]["level"], json!(2));
    assert_eq!(blocks[1]["runs"][1]["bold"], json!(true));
    assert_eq!(blocks[1]["runs"][1]["color"], json!("#336699"));
    assert_eq!(blocks[2]["rows"][1][1][0]["runs"][0]["text"], json!("cell"));
    assert_eq!(got["stats"]["words"], json!(3));

    let hits = ok(json!({"op": "writer.find", "doc": doc, "needle": "world"}));
    assert_eq!(hits, json!([{"para": {"block": 1}, "start": 1, "end": 6}]));
    assert_eq!(ok(json!({"op": "writer.replace_all", "doc": doc, "needle": "o", "replacement": "0"})), json!(2));
    let merged = ok(json!({"op": "writer.merge", "doc": doc, "para": {"block": 1}}));
    assert_eq!(merged, json!({"para": {"block": 0}, "at": 5}));
    assert_eq!(err_kind(json!({"op": "writer.attrs", "doc": doc, "para": p0, "start": 0, "end": 1, "patch": {"link": "javascript:x"}})), "invalid");
    assert_eq!(err_kind(json!({"op": "writer.set_text", "doc": doc, "para": {"block": 99}, "text": "x"})), "invalid");

    let path = temp("doc.odt");
    ok(json!({"op": "save", "doc": doc, "path": path}));
    let reopened = ok(json!({"op": "open", "path": path}))["doc"].clone();
    let again = ok(json!({"op": "writer.get", "doc": reopened}));
    assert_eq!(again["blocks"], ok(json!({"op": "writer.get", "doc": doc}))["blocks"]);
    let html = temp("doc.html");
    ok(json!({"op": "save", "doc": doc, "path": html}));
    let html = std::fs::read_to_string(&html).expect("html");
    assert!(html.contains("<h2>Hell0 <span style=\"color:#336699\"><strong>w0rld</strong></span></h2>"), "{html}");
}

#[test]
fn math_session() {
    let doc = ok(json!({"op": "new", "kind": "math", "source": "a over b"}))["doc"].clone();
    let got = ok(json!({"op": "math.get", "doc": doc}));
    assert_eq!(got["tree"]["t"], json!("frac"));
    let set = ok(json!({"op": "math.set", "doc": doc, "source": "sqrt{x^2 +"}));
    assert!(!set["errors"].as_array().expect("errors").is_empty());
    let preview = ok(json!({"op": "math.parse", "source": "%alpha"}));
    assert_eq!(preview["tree"], json!({"t": "ident", "text": "α", "italic": false}));
    assert!(ok(json!({"op": "math.mathml", "doc": doc})).as_str().expect("mathml").contains("<msqrt>"));
    assert_eq!(ok(json!({"op": "math.symbols"})).as_array().expect("symbols").len(), 54);
    let path = temp("formula.odf");
    ok(json!({"op": "math.set", "doc": doc, "source": "E = m c^2"}));
    ok(json!({"op": "save", "doc": doc, "path": path}));
    let reopened = ok(json!({"op": "open", "path": path}));
    assert_eq!(reopened["kind"], json!("math"));
    assert_eq!(ok(json!({"op": "math.get", "doc": reopened["doc"]}))["source"], json!("E = m c^2"));
}

#[test]
fn transliteration() {
    let scripts = ok(json!({"op": "indic.scripts"}));
    assert_eq!(scripts.as_array().expect("scripts").len(), 7);
    let t = |mode: &str, text: &str, script: &str| {
        ok(json!({"op": "indic.translit", "mode": mode, "text": text, "script": script}))
    };
    assert_eq!(t("roman", "satyamEva jayatE", "telu"), json!("సత్యమేవ జయతే"));
    assert_eq!(t("roman", "namastE", "deva"), json!("नमस्ते"));
    assert_eq!(t("script", "నమస్తే", "taml"), json!("நமஸ்தே"));
    assert_eq!(t("to_iast", "धर्मः", "deva"), json!("dharmaḥ"));
    assert_eq!(t("from_iast", "kṛṣṇa", "knda"), json!("ಕೃಷ್ಣ"));
    assert_eq!(ok(json!({"op": "indic.translit", "text": "108", "script": "deva", "native_digits": true})), json!("१०८"));
    assert_eq!(err_kind(json!({"op": "indic.translit", "text": "x", "script": "latn"})), "invalid");
    assert_eq!(err_kind(json!({"op": "indic.translit", "text": "x", "script": "deva", "mode": "nope"})), "invalid");
    assert_eq!(ok(json!({"op": "indic.detect", "text": "abc తెలుగు"})), json!("telu"));

    let doc = ok(json!({"op": "new", "kind": "calc"}))["doc"].clone();
    ok(json!({"op": "calc.paste", "doc": doc, "sheet": 0, "cell": "A1", "rows": "rAma\t5\nsItA\t=B1*2\n"}));
    let n = ok(json!({"op": "calc.transliterate", "doc": doc, "sheet": 0, "range": "A1:B2", "mode": "roman", "script": "deva"}));
    assert_eq!(n, json!(2));
    assert_eq!(ok(json!({"op": "calc.cell", "doc": doc, "sheet": 0, "cell": "A2"}))["display"], json!("सीता"));
    assert_eq!(ok(json!({"op": "calc.cell", "doc": doc, "sheet": 0, "cell": "B2"}))["display"], json!("10"));
    assert_eq!(err_kind(json!({"op": "calc.transliterate", "doc": doc, "sheet": 0, "range": "A1", "script": "zzzz"})), "invalid");
}

#[test]
fn opening_files_is_defensive() {
    assert_eq!(err_kind(json!({"op": "open", "path": temp("missing.ods")})), "io");
    let exe = temp("evil.exe");
    std::fs::write(&exe, b"MZ").expect("write");
    assert_eq!(err_kind(json!({"op": "open", "path": exe})), "unsupported");
    let fake = temp("fake.ods");
    std::fs::write(&fake, b"PK\x03\x04 not really a zip").expect("write");
    assert_eq!(err_kind(json!({"op": "open", "path": fake})), "zip");
    let txt = temp("notes.txt");
    std::fs::write(&txt, b"line 1\nline 2").expect("write");
    assert_eq!(ok(json!({"op": "open", "path": txt}))["kind"], json!("writer"));
}

#[test]
fn writer_page_setup_header_footer_and_templates() {
    let doc = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    let sizes = ok(json!({"op": "paper_sizes"}));
    let card = sizes["papers"].as_array().expect("papers").iter().find(|p| p["id"] == "card_4x6").expect("card").clone();
    ok(json!({"op": "writer.page", "doc": doc, "width": card["width"], "height": card["height"], "margin": 18}));
    assert_eq!(err_kind(json!({"op": "writer.page", "doc": doc, "width": 5, "height": 5, "margin": 0})), "invalid");
    ok(json!({"op": "writer.header", "doc": doc, "on": true}));
    let h0 = json!({"area": "header", "block": 0});
    ok(json!({"op": "writer.set_text", "doc": doc, "para": h0, "text": "Page "}));
    ok(json!({"op": "writer.field", "doc": doc, "para": h0, "at": 5, "field": "page_number"}));
    assert_eq!(err_kind(json!({"op": "writer.field", "doc": doc, "para": h0, "at": 0, "field": "date"})), "invalid");
    assert_eq!(err_kind(json!({"op": "writer.para", "doc": doc, "para": {"area": "side", "block": 0}})), "invalid");
    let split = ok(json!({"op": "writer.split", "doc": doc, "para": h0, "at": 0}));
    assert_eq!(split, json!({"area": "header", "block": 1}));
    ok(json!({"op": "writer.spacing", "doc": doc, "para": {"block": 0}, "indent": 36, "space_before": 6}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["paper"], json!("card_4x6"));
    assert_eq!(got["header"][1]["runs"][1]["field"], json!("page_number"));
    assert_eq!(got["footer"], json!([]));
    assert_eq!(got["blocks"][0]["indent"], json!(36.0));
    ok(json!({"op": "writer.letterhead", "doc": doc, "name": "Name", "details": "Street", "contact": "mail", "align": "center", "color": "#1f5fbf"}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["header"][0]["runs"][0]["text"], json!("Name"));
    assert_eq!(got["footer"][0]["align"], json!("center"));

    let env = ok(json!({"op": "new_envelope", "width": 623.6, "height": 311.8, "margin": 28.8, "sender": "Me", "recipient": "You\nTown"}));
    let got = ok(json!({"op": "writer.get", "doc": env["doc"]}));
    assert_eq!(got["paper"], json!("env_dl"));
    assert_eq!(got["blocks"].as_array().map(Vec::len), Some(3));
    let cards = ok(json!({"op": "new_index_cards", "width": 360, "height": 216, "margin": 18, "count": 2}));
    assert_eq!(ok(json!({"op": "writer.get", "doc": cards["doc"]}))["blocks"][2]["type"], json!("page_break"));
    let labels = ok(json!({"op": "new_labels", "sheet": "5160", "text": "A\nB", "same": true}));
    let got = ok(json!({"op": "writer.get", "doc": labels["doc"]}));
    assert_eq!(got["blocks"][0]["borders"], json!(false));
    assert_eq!(err_kind(json!({"op": "new_labels", "sheet": "nope"})), "invalid");
}

#[test]
fn writer_fonts_and_page_styles() {
    let doc = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    let p0 = json!({"block": 0});
    ok(json!({"op": "writer.set_text", "doc": doc, "para": p0, "text": "Hello"}));
    let (from, to) = (json!({"para": p0, "at": 0}), json!({"para": p0, "at": 5}));
    ok(json!({"op": "writer.format_range", "doc": doc, "from": from, "to": to, "patch": {"font": "Noto Sans"}}));
    assert_eq!(err_kind(json!({"op": "writer.format_range", "doc": doc, "from": from, "to": to, "patch": {"font": 3}})), "invalid");
    ok(json!({"op": "writer.defaults", "doc": doc, "font": "Noto Serif", "color": "#333333"}));
    ok(json!({"op": "writer.page_style", "doc": doc, "name": "Cover", "font": "Noto Sans Tamil", "color": null, "background": "#fff4d6"}));
    assert_eq!(err_kind(json!({"op": "writer.page_style", "doc": doc, "name": "Cover"})), "invalid");
    ok(json!({"op": "writer.insert_page_break", "doc": doc, "at": 1, "style": "Cover"}));
    assert_eq!(err_kind(json!({"op": "writer.insert_page_break", "doc": doc, "at": 1, "style": "Nope"})), "invalid");
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["blocks"][0]["runs"][0]["font"], json!("Noto Sans"));
    assert_eq!(got["blocks"][1], json!({"type": "page_break", "style": "Cover"}));
    assert_eq!(got["defaults"], json!({"font": "Noto Serif", "color": "#333333"}));
    assert_eq!(got["page_styles"][1], json!({"name": "Cover", "font": "Noto Sans Tamil", "background": "#fff4d6"}));
    assert_eq!(got["page_style_of"], json!([0, 1]));
    ok(json!({"op": "writer.page_style", "doc": doc, "old": "Cover", "name": "Title"}));
    ok(json!({"op": "writer.set_page_style", "doc": doc, "page": 0, "name": "Title"}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["first_style"], json!("Title"));
    assert_eq!(got["blocks"][1]["style"], json!("Title"));
    ok(json!({"op": "writer.remove_page_style", "doc": doc, "name": "Title"}));
    assert_eq!(err_kind(json!({"op": "writer.remove_page_style", "doc": doc, "name": "Default"})), "invalid");
    let styles = ok(json!({"op": "writer.page_styles", "doc": doc}));
    assert_eq!(styles["page_style_of"], json!([0, 0]));
    assert_eq!(styles["page_styles"], json!([{"name": "Default"}]));
}

#[test]
fn pdf_is_built_from_page_images() {
    // A 1×1 white PNG, written by hand: signature, IHDR, IDAT, IEND.
    let png: &[u8] = &[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00,
        0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00,
        0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xFF, 0xFF, 0x3F, 0x00, 0x05, 0xFE, 0x02, 0xFE, 0xDC,
        0xCC, 0x59, 0xE7, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ];
    let page = temp("page1.png");
    std::fs::write(&page, png).expect("write png");
    let out = temp("out.pdf");
    let n = ok(json!({"op": "pdf_from_pngs", "pngs": [page, page], "width": 595.28, "height": 841.89, "path": out, "title": "T"}));
    assert_eq!(n, json!(2));
    let pdf = std::fs::read(&out).expect("pdf");
    assert!(pdf.starts_with(b"%PDF-1.4"));
    assert_eq!(err_kind(json!({"op": "pdf_from_pngs", "pngs": [out], "width": 100, "height": 100, "path": temp("x.pdf")})), "invalid");
    assert_eq!(err_kind(json!({"op": "pdf_from_pngs", "pngs": [], "width": 100, "height": 100, "path": temp("y.pdf")})), "invalid");
}

#[test]
fn calc_page_setup() {
    let doc = ok(json!({"op": "new", "kind": "calc"}))["doc"].clone();
    let page = ok(json!({"op": "calc.page", "doc": doc}));
    assert_eq!(page["paper"], json!("a4"));
    assert_eq!((page["scale"].clone(), page["grid"].clone()), (json!(100), json!(true)));
    ok(json!({"op": "calc.set_page", "doc": doc, "width": 841.89, "height": 595.28, "margin": 36, "fit_width": true, "grid": false}));
    let page = ok(json!({"op": "calc.page", "doc": doc}));
    assert_eq!((page["fit_width"].clone(), page["grid"].clone(), page["paper"].clone()), (json!(true), json!(false), json!("a4")));
    assert_eq!(err_kind(json!({"op": "calc.set_page", "doc": doc, "width": 841.89, "height": 595.28, "margin": 36, "scale": 1000})), "invalid");
    assert_eq!(ok(json!({"op": "info", "doc": doc}))["can_undo"], json!(true));
}

#[test]
fn calc_print_area() {
    let doc = ok(json!({"op": "new", "kind": "calc"}))["doc"].clone();
    assert_eq!(ok(json!({"op": "calc.print_area", "doc": doc, "sheet": 0})), json!({"range": null, "repeat_rows": null}));
    ok(json!({"op": "calc.set_print_area", "doc": doc, "sheet": 0, "range": "$A$1:$D$20", "repeat_rows": "1:2"}));
    assert_eq!(ok(json!({"op": "calc.print_area", "doc": doc, "sheet": 0})), json!({"range": "A1:D20", "repeat_rows": "1:2"}));
    ok(json!({"op": "calc.set_print_area", "doc": doc, "sheet": 0, "range": "", "repeat_rows": "3"}));
    assert_eq!(ok(json!({"op": "calc.print_area", "doc": doc, "sheet": 0})), json!({"range": null, "repeat_rows": "3"}));
    assert_eq!(err_kind(json!({"op": "calc.set_print_area", "doc": doc, "sheet": 0, "range": "nonsense"})), "invalid");
    assert_eq!(err_kind(json!({"op": "calc.set_print_area", "doc": doc, "sheet": 0, "repeat_rows": "0"})), "invalid");
    assert_eq!(err_kind(json!({"op": "calc.set_print_area", "doc": doc, "sheet": 0, "repeat_rows": "5:2"})), "invalid");
}

/// A minimal OOXML package: `_rels/.rels` pointing at `main`, plus parts.
fn ooxml(main: &str, parts: &[(&str, String)]) -> Vec<u8> {
    let mut pkg = office_odf::Package::new("");
    let rels = format!(
        "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\
         <Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"{main}\"/></Relationships>"
    );
    pkg.insert("_rels/.rels", rels.into_bytes()).expect("rels");
    for (name, xml) in parts {
        pkg.insert(*name, xml.clone().into_bytes()).expect("part");
    }
    pkg.write().expect("zip")
}

#[test]
fn word_and_excel_files_open_read_only() {
    let docx = ooxml("word/document.xml", &[(
        "word/document.xml",
        "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\
         <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Hello from Word</w:t></w:r></w:p></w:body></w:document>".to_owned(),
    )]);
    let path = temp("letter.docx");
    std::fs::write(&path, docx).expect("write docx");
    let opened = ok(json!({"op": "open", "path": path}));
    assert_eq!(opened["kind"], json!("writer"));
    let got = ok(json!({"op": "writer.get", "doc": opened["doc"]}));
    assert_eq!(got["blocks"][0]["runs"][0]["text"], json!("Hello from Word"));
    assert_eq!(got["blocks"][0]["runs"][0]["bold"], json!(true));
    // Saving back to Word works and clears "modified"; the copy reopens.
    ok(json!({"op": "writer.set_text", "doc": opened["doc"], "para": {"block": 0}, "text": "Hello again"}));
    let saved = ok(json!({"op": "save", "doc": opened["doc"], "path": temp("copy.docx")}));
    assert_eq!(saved["modified"], json!(false));
    let again = ok(json!({"op": "open", "path": temp("copy.docx")}));
    assert_eq!(ok(json!({"op": "writer.get", "doc": again["doc"]}))["blocks"][0]["runs"][0]["text"], json!("Hello again"));

    let main = "xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"";
    let xlsx = ooxml("xl/workbook.xml", &[
        ("xl/workbook.xml", format!("<workbook {main}><sheets><sheet name=\"Data\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>")),
        ("xl/_rels/workbook.xml.rels", "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\
          <Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>".to_owned()),
        ("xl/worksheets/sheet1.xml", format!("<worksheet {main}><sheetData><row r=\"1\"><c r=\"A1\"><v>2</v></c><c r=\"B1\"><f>A1*21</f><v>42</v></c></row></sheetData></worksheet>")),
    ]);
    let path = temp("book.xlsx");
    std::fs::write(&path, xlsx).expect("write xlsx");
    let opened = ok(json!({"op": "open", "path": path}));
    assert_eq!(opened["kind"], json!("calc"));
    let cell = ok(json!({"op": "calc.cell", "doc": opened["doc"], "sheet": 0, "cell": "B1"}));
    assert_eq!((cell["input"].clone(), cell["display"].clone()), (json!("=A1*21"), json!("42")));
    assert_eq!(ok(json!({"op": "calc.sheets", "doc": opened["doc"]}))[0]["name"], json!("Data"));
    ok(json!({"op": "save", "doc": opened["doc"], "path": temp("copy.xlsx")}));
    let again = ok(json!({"op": "open", "path": temp("copy.xlsx")}));
    let cell = ok(json!({"op": "calc.cell", "doc": again["doc"], "sheet": 0, "cell": "B1"}));
    assert_eq!((cell["input"].clone(), cell["display"].clone()), (json!("=A1*21"), json!("42")));

    // Old binary Office files get a clear message.
    let mut ole = vec![0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    ole.resize(512, 0);
    let path = temp("old.doc");
    std::fs::write(&path, ole).expect("write doc");
    assert_eq!(err_kind(json!({"op": "open", "path": path})), "unsupported");
}

#[test]
fn impress_and_draw_documents() {
    let doc = ok(json!({"op": "new", "kind": "impress"}));
    assert_eq!(doc["kind"], "impress");
    let d = doc["doc"].clone();
    let got = ok(json!({"op": "draw.get", "doc": d}));
    assert_eq!(got["kind"], "impress");
    assert_eq!(got["pages"].as_array().map(Vec::len), Some(1));
    assert_eq!(got["pages"][0]["title"], "Slide 1");
    assert_eq!(got["pages"][0]["shapes"][0]["placeholder"], "title");
    ok(json!({"op": "draw.add_page", "doc": d, "at": 1, "layout": "content"}));
    let ids = ok(json!({"op": "shapes.add", "doc": d, "page": 1, "shapes": [
        {"kind": "ellipse", "x": 10, "y": 10, "w": 100, "h": 50, "text": "Hi", "fill": "#ff0000", "bold": true},
        {"kind": "diagram", "x": 10, "y": 100, "w": 200, "h": 100, "source": "graph LR\nA-->B"},
        {"kind": "polygon", "x": 0, "y": 0, "w": 50, "h": 50, "points": [[0, 0], [1, 0], [0.5, 1]]},
    ]}));
    let ids: Vec<u64> = ids.as_array().expect("ids").iter().filter_map(Value::as_u64).collect();
    assert_eq!(ids.len(), 3);
    let page = ok(json!({"op": "draw.page", "doc": d, "page": 1}));
    let shapes = page["shapes"].as_array().expect("shapes");
    assert_eq!(shapes[2]["fill"], "#ff0000");
    assert_eq!(shapes[2]["style"]["bold"], true);
    assert!(shapes[3]["figure"]["items"].as_array().is_some_and(|i| !i.is_empty()), "diagrams carry their figure");
    // Typing in a shape coalesces into one undo step.
    for text in ["a", "ab", "abc"] {
        ok(json!({"op": "shapes.update", "doc": d, "page": 1, "key": "text", "updates": [{"id": ids[0], "patch": {"text": text}}]}));
    }
    ok(json!({"op": "undo", "doc": d}));
    assert_eq!(ok(json!({"op": "draw.page", "doc": d, "page": 1}))["shapes"][2]["text"], "Hi");
    ok(json!({"op": "shapes.order", "doc": d, "page": 1, "id": ids[0], "to": "back"}));
    assert_eq!(ok(json!({"op": "shapes.copy", "doc": d, "page": 1, "ids": [ids[0]]})), json!(1));
    let pasted = ok(json!({"op": "shapes.paste", "doc": d, "page": 0}));
    assert_eq!(pasted.as_array().map(Vec::len), Some(1));
    ok(json!({"op": "shapes.remove", "doc": d, "page": 1, "ids": [ids[1]]}));
    ok(json!({"op": "draw.page_props", "doc": d, "page": 1, "name": "Two", "background": "#eeeeee", "notes": "say it"}));
    ok(json!({"op": "draw.move_page", "doc": d, "from": 1, "to": 0}));
    ok(json!({"op": "draw.duplicate_page", "doc": d, "page": 0}));
    assert_eq!(err_kind(json!({"op": "shapes.update", "doc": d, "page": 0, "updates": [{"id": 9999, "patch": {}}]})), "invalid");
    assert_eq!(err_kind(json!({"op": "shapes.add", "doc": d, "page": 0, "shapes": [{"kind": "blob", "x": 0, "y": 0, "w": 1, "h": 1}]})), "invalid");

    let path = temp("deck.odp");
    ok(json!({"op": "save", "doc": d, "path": path}));
    assert_eq!(ok(json!({"op": "info", "doc": d}))["modified"], false);
    assert_eq!(err_kind(json!({"op": "save", "doc": d, "path": temp("deck.odg")})), "unsupported");
    let svg = temp("slide.svg");
    ok(json!({"op": "save", "doc": d, "path": svg, "page": 0}));
    assert!(std::fs::read_to_string(&svg).expect("svg").contains("<svg"));
    let back = ok(json!({"op": "open", "path": path}));
    assert_eq!(back["kind"], "impress");
    let got = ok(json!({"op": "draw.get", "doc": back["doc"]}));
    assert_eq!(got["pages"].as_array().map(Vec::len), Some(3));
    assert_eq!(got["pages"][0]["name"], "Two");
    assert_eq!(got["pages"][0]["notes"], "say it");

    let draw = ok(json!({"op": "new", "kind": "draw"}));
    assert_eq!(draw["kind"], "draw");
    ok(json!({"op": "draw.set_size", "doc": draw["doc"], "width": 400, "height": 300}));
    assert_eq!(err_kind(json!({"op": "draw.set_size", "doc": draw["doc"], "width": 1, "height": 300})), "invalid");
    let odg = temp("pic.odg");
    ok(json!({"op": "save", "doc": draw["doc"], "path": odg}));
    assert_eq!(ok(json!({"op": "open", "path": odg}))["kind"], "draw");
    std::fs::write(temp("x.pptx"), b"PK").expect("write");
    assert_eq!(err_kind(json!({"op": "open", "path": temp("x.pptx")})), "unsupported");
}

#[test]
fn writer_pictures_diagrams_and_drawings() {
    let png = temp("dot.png");
    std::fs::write(&png, resvg::tiny_skia::Pixmap::new(30, 20).expect("pixmap").encode_png().expect("png")).expect("write");
    let d = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    ok(json!({"op": "writer.insert_image", "doc": d, "at": 0, "path": png}));
    ok(json!({"op": "writer.insert_diagram", "doc": d, "at": 1, "source": "sequenceDiagram\nA->>B: hi"}));
    ok(json!({"op": "writer.insert_drawing", "doc": d, "at": 2, "width": 200, "height": 100}));
    let blocks = ok(json!({"op": "writer.get", "doc": d}))["blocks"].clone();
    assert_eq!(blocks[0]["type"], "image");
    assert_eq!(blocks[0]["width"], 22.5, "30 px at 96 dpi");
    assert_eq!(blocks[1]["type"], "diagram");
    assert!(blocks[1]["height"].as_f64().is_some_and(|h| h > 10.0));
    assert!(blocks[1]["figure"]["items"].is_array());
    assert_eq!(blocks[2]["type"], "drawing");
    let id = blocks[0]["image"].as_str().expect("id").to_owned();
    let data = ok(json!({"op": "image.data", "doc": d, "id": id}));
    assert_eq!(data["format"], "png");
    assert_eq!((data["width"].as_u64(), data["height"].as_u64()), (Some(30), Some(20)));
    assert!(data["data"].as_str().is_some_and(|s| s.starts_with("iVBOR")));
    // Shapes in the canvas.
    let ids = ok(json!({"op": "shapes.add", "doc": d, "block": 2, "shapes": [{"kind": "rect", "x": 0, "y": 0, "w": 50, "h": 20}]}));
    assert_eq!(ids, json!([1]));
    ok(json!({"op": "shapes.insert_image", "doc": d, "block": 2, "path": png}));
    assert_eq!(err_kind(json!({"op": "shapes.add", "doc": d, "block": 0, "shapes": []})), "invalid");
    ok(json!({"op": "writer.frame", "doc": d, "block": 0, "width": 45, "align": "right", "description": "dot"}));
    ok(json!({"op": "writer.frame", "doc": d, "block": 1, "source": "pie\n\"a\": 1"}));
    let blocks = ok(json!({"op": "writer.get", "doc": d}))["blocks"].clone();
    assert_eq!((blocks[0]["width"].as_f64(), blocks[0]["height"].as_f64()), (Some(45.0), Some(30.0)));
    assert_eq!(blocks[0]["align"], "right");
    assert_eq!(blocks[2]["shapes"].as_array().map(Vec::len), Some(2));
    for ext in ["odt", "docx", "html", "md"] {
        let path = temp(&format!("pics.{ext}"));
        ok(json!({"op": "save", "doc": d, "path": path}));
    }
    let back = ok(json!({"op": "open", "path": temp("pics.odt")}));
    let blocks = ok(json!({"op": "writer.get", "doc": back["doc"]}))["blocks"].clone();
    assert_eq!(blocks[0]["description"], "dot");
    assert_eq!(blocks[1]["source"], "pie\n\"a\": 1");
    assert_eq!(blocks[2]["shapes"].as_array().map(Vec::len), Some(2));
    let bad = temp("bad.png");
    std::fs::write(&bad, b"not a picture").expect("write");
    assert_eq!(err_kind(json!({"op": "writer.insert_image", "doc": d, "at": 0, "path": bad})), "unsupported");
}

#[test]
fn mermaid_preview_is_stateless_and_total() {
    let r = ok(json!({"op": "mermaid.render", "source": "graph TD\nA-->"}));
    assert_eq!(r["kind"], "flowchart");
    assert_eq!(r["errors"].as_array().map(Vec::len), Some(1));
    assert!(r["figure"]["width"].as_f64().is_some_and(|w| w > 0.0));
    let svg = ok(json!({"op": "mermaid.svg", "source": "pie\n\"x\": 2"}));
    assert!(svg.as_str().is_some_and(|s| s.starts_with("<svg")));
    let huge = "graph TD\n".to_owned() + &"A-->B\n".repeat(20_000);
    assert_eq!(err_kind(json!({"op": "mermaid.render", "source": huge})), "limit");
}

#[test]
fn plain_text_stays_as_it_is() {
    let text = "# one\n1. *two*\n\n| a | b |\n|---|---|";
    let runs = |doc: &Value| -> Vec<String> {
        let blocks = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
        blocks.as_array().expect("blocks").iter().map(|b| b["runs"][0]["text"].as_str().unwrap_or("").to_string()).collect()
    };
    let doc = ok(json!({"op": "new_text", "text": text}))["doc"].clone();
    assert_eq!(runs(&doc), ["# one", "1. *two*", "", "| a | b |", "|---|---|"]);
    assert_eq!(ok(json!({"op": "writer.insert_markdown", "doc": doc, "at": 1, "text": text, "plain": true})), json!({"blocks": 5}));
    assert_eq!(runs(&doc)[..3], ["# one", "# one", "1. *two*"]);
    ok(json!({"op": "undo", "doc": doc}));
    assert_eq!(runs(&doc).len(), 5);
    ok(json!({"op": "close", "doc": doc}));
    assert_eq!(err_kind(json!({"op": "ai.ocr", "url": "http://example.com", "model": "m", "picture": ""})), "invalid");
    assert_eq!(err_kind(json!({"op": "ai.ocr", "model": "m"})), "invalid");
    let summary = |of: &str, url: &str, text: String| err_kind(json!({"op": "ai.summary", "url": url, "model": "m", "of": of, "words": 100, "text": text}));
    assert_eq!(summary("poem", "http://127.0.0.1:1", String::new()), "invalid");
    assert_eq!(summary("part", "http://example.com", String::new()), "invalid");
    assert_eq!(summary("part", "http://127.0.0.1:1", "x".repeat((4 << 20) + 1)), "limit");
}

#[test]
fn selected_text_changes_script() {
    let doc = ok(json!({"op": "new_markdown", "text": "**సత్యమేవ** జయతే, Akshara\n\nదేవనాగరి"}))["doc"].clone();
    let text = |doc: &Value| -> Vec<String> {
        let blocks = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
        blocks.as_array().expect("blocks").iter().map(|b| b["runs"].as_array().expect("runs").iter().map(|r| r["text"].as_str().unwrap_or("")).collect()).collect()
    };
    let from = json!({"para": {"block": 0}, "at": 0});
    let all = |at: usize| json!({"para": {"block": 1}, "at": at});
    let convert = |mode: &str, script: &str, to: Value| ok(json!({"op": "writer.transliterate", "doc": doc, "from": from, "to": to, "mode": mode, "script": script}));

    // Other text, such as English, stays as it is; so does the formatting.
    let end = convert("script", "deva", all(8));
    assert_eq!(text(&doc), ["सत्यमेव जयते, Akshara", "देवनागरि"]);
    assert_eq!(end, json!({"para": {"block": 1}, "at": 8}));
    let blocks = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
    assert_eq!(blocks[0]["runs"][0]["bold"], json!(true));
    assert_eq!(blocks[0]["runs"][0]["text"], json!("सत्यमेव"));

    let end = convert("to_iast", "deva", end);
    assert_eq!(text(&doc), ["satyameva jayate, Akshara", "devanāgari"]);
    // IAST lower-cases English, so only part of the text goes back.
    convert("from_iast", "telu", json!({"para": {"block": 0}, "at": 16}));
    assert_eq!(text(&doc)[0], "సత్యమేవ జయతే, Akshara");
    assert_eq!(end, json!({"para": {"block": 1}, "at": 10}));
    ok(json!({"op": "undo", "doc": doc}));
    assert_eq!(text(&doc), ["satyameva jayate, Akshara", "devanāgari"]);

    assert_eq!(err_kind(json!({"op": "writer.transliterate", "doc": doc, "from": from, "to": all(1), "mode": "rot13", "script": "deva"})), "invalid");
    assert_eq!(err_kind(json!({"op": "writer.transliterate", "doc": doc, "from": from, "to": all(1), "mode": "script", "script": "klingon"})), "invalid");
    assert_eq!(text(&doc), ["satyameva jayate, Akshara", "devanāgari"]);
    ok(json!({"op": "close", "doc": doc}));
}

#[test]
fn markdown_documents() {
    let md = "# Plan\n\nIntro with **bold**.\n\n- one\n- two\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n```mermaid\ngraph LR; A-->B\n```\n";
    let doc = ok(json!({"op": "new_markdown", "text": md}))["doc"].clone();
    let blocks = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
    let kinds: Vec<String> = blocks.as_array().expect("blocks").iter().map(|b| b["type"].as_str().unwrap_or("").to_string()).collect();
    assert!(kinds.contains(&"table".to_string()) && kinds.contains(&"diagram".to_string()), "{blocks}");
    assert_eq!(blocks[0]["kind"], json!("heading"));

    // Inserting into an existing document is one undo step.
    let n = ok(json!({"op": "writer.insert_markdown", "doc": doc, "at": 1, "text": "## Added\n\ntext"}))["blocks"].clone();
    assert_eq!(n, json!(2));
    let blocks = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
    assert_eq!(blocks[1]["runs"][0]["text"], json!("Added"));
    ok(json!({"op": "undo", "doc": doc}));
    let after = ok(json!({"op": "writer.get", "doc": doc}))["blocks"].clone();
    assert_eq!(after.as_array().map(Vec::len), Some(blocks.as_array().map_or(0, Vec::len) - 2));

    // .md files open as Writer documents.
    let path = temp("notes.md");
    std::fs::write(&path, "# Notes\n\n1. first\n").expect("write");
    let opened = ok(json!({"op": "open", "path": path}));
    assert_eq!(opened["kind"], json!("writer"));
}

#[test]
fn ai_chat_with_a_local_server() {
    use std::io::{BufRead, BufReader, Read, Write};
    // Refuses anything but loopback, before connecting.
    assert_eq!(err_kind(json!({"op": "ai.models", "url": "http://10.0.0.1:11434"})), "invalid");
    assert_eq!(err_kind(json!({"op": "ai.chat", "url": "https://localhost", "model": "m", "messages": []})), "invalid");

    for options in [json!({"temperature": 9}), json!({"num_ctx": 1.5}), json!({"think": "maybe"}), json!([])] {
        assert_eq!(err_kind(json!({"op": "ai.chat", "model": "m", "messages": [], "options": options})), "invalid");
    }
    let long = "x".repeat(5 << 20);
    let message = json!({"role": "user", "content": "x", "files": [{"name": "a", "text": long}]});
    assert_eq!(err_kind(json!({"op": "ai.chat", "model": "m", "messages": [message]})), "limit");

    let message = json!({"role": "user", "content": "x", "files": [{"name": "a", "text": "", "media": ["A".repeat(33 << 20)]}]});
    assert_eq!(err_kind(json!({"op": "ai.chat", "model": "m", "messages": [message]})), "limit");

    let l = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let url = format!("http://127.0.0.1:{}", l.local_addr().expect("addr").port());
    std::thread::spawn(move || {
        // First the list of models is asked for, to see where the model runs.
        let (s, _) = l.accept().expect("accept");
        let mut head = BufReader::new(&s).lines().map(|l| l.expect("header"));
        assert!(head.next().is_some_and(|l| l.starts_with("GET /api/tags ")));
        assert!(head.any(|l| l.is_empty()));
        (&s).write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}").expect("write");
        drop(s);
        let (s, _) = l.accept().expect("accept");
        let mut r = BufReader::new(s.try_clone().expect("clone"));
        let mut len = 0;
        loop {
            let mut h = String::new();
            r.read_line(&mut h).expect("header");
            if h.trim().is_empty() {
                break;
            }
            if let Some(v) = h.to_ascii_lowercase().strip_prefix("content-length:") {
                len = v.trim().parse().expect("len");
            }
        }
        let mut body = vec![0; len];
        r.read_exact(&mut body).expect("body");
        let body = String::from_utf8_lossy(&body);
        assert!(body.contains("Markdown"), "the document prompt is sent: {body}");
        let v: Value = serde_json::from_str(&body).expect("json");
        assert_eq!(v["messages"][1]["content"], json!("<file name=\"a.txt\">\nnotes\n</file>\n\n<file name=\"b.png\">\n(media 1 of this message)\nA picture.\n</file>\n\nwrite a letter from @a.txt"));
        assert_eq!(v["messages"][1]["images"], json!(["aGk="]));
        assert_eq!(v["options"], json!({"num_ctx": 8192}));
        let reply = "{\"message\":{\"thinking\":\"Hmm\"}}\n{\"message\":{\"content\":\"# Letter\\n\\nDear\"}}\n{\"message\":{\"content\":\" Sir\"},\"done\":true,\"done_reason\":\"stop\",\"prompt_eval_count\":90,\"eval_count\":10}\n";
        let out = format!("HTTP/1.1 200 OK\r\nContent-Length: {}\r\n\r\n{reply}", reply.len());
        (&s).write_all(out.as_bytes()).expect("write");
    });
    let message = json!({"role": "user", "content": "write a letter from @a.txt", "files": [
        {"name": "a.txt", "text": "notes\n"}, {"name": "b.png", "text": "A picture.", "media": ["aGk="]},
    ]});
    let options = json!({"num_ctx": 8192, "temperature": null});
    let job = ok(json!({"op": "ai.chat", "url": url, "model": "m", "messages": [message], "options": options}))["job"].clone();
    let mut last = Value::Null;
    for _ in 0..500 {
        last = ok(json!({"op": "ai.poll", "job": job}));
        if last["done"] == json!(true) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    assert_eq!(last["done"], json!(true), "{last}");
    assert_eq!(last["error"], Value::Null);
    assert_eq!(last["text"], json!("# Letter\n\nDear Sir"));
    assert_eq!(last["thinking"], json!("Hmm"));
    // The server is gone, so only the requested context size is known.
    assert_eq!((&last["tokens"], &last["context"], &last["cut_off"]), (&json!(100), &json!(8192), &json!(false)));
    // A finished job is forgotten after it is reported.
    assert_eq!(err_kind(json!({"op": "ai.poll", "job": job})), "invalid");
}

#[test]
fn the_text_of_files_can_be_read() {
    let text = |path: &str| ok(json!({"op": "file_text", "path": path}))["text"].as_str().expect("text").to_owned();

    let odt = temp("text.odt");
    let doc = ok(json!({"op": "new_markdown", "text": "# నివేదిక\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"}))["doc"].clone();
    ok(json!({"op": "save", "doc": doc, "path": odt}));
    ok(json!({"op": "close", "doc": doc}));
    let found = text(&odt);
    assert!(found.contains("# నివేదిక") && found.contains("| 1 | 2 |"), "{found}");

    let ods = temp("text.ods");
    let doc = ok(json!({"op": "new", "kind": "calc"}))["doc"].clone();
    ok(json!({"op": "calc.set_input", "doc": doc, "sheet": 0, "cell": "A1", "text": "-x"}));
    ok(json!({"op": "calc.set_input", "doc": doc, "sheet": 0, "cell": "B1", "text": "=1+2"}));
    ok(json!({"op": "save", "doc": doc, "path": ods}));
    ok(json!({"op": "close", "doc": doc}));
    let found = text(&ods);
    assert!(found.starts_with("## ") && found.contains("\n-x,3\n"), "{found}");

    let code = temp("script.py");
    std::fs::write(&code, "print('hi')\n").expect("write");
    assert_eq!(text(&code), "print('hi')\n");

    let svg = temp("drawing.svg");
    std::fs::write(&svg, "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10\" height=\"10\"/>").expect("write");
    assert!(ok(json!({"op": "svg_to_png", "path": svg})).as_str().expect("base64").starts_with("iVBORw0KGgo"));
    assert_eq!(err_kind(json!({"op": "svg_to_png", "path": code})), "unsupported");

    let kind = |name: &str, data: &[u8]| {
        let path = temp(name);
        std::fs::write(&path, data).expect("write");
        err_kind(json!({"op": "file_text", "path": path}))
    };
    assert_eq!(kind("empty.txt", b" \n"), "invalid");
    assert_eq!(kind("picture.png", b"\x89PNG\r\n\x1a\n\0"), "unsupported");
    assert_eq!(kind("long.txt", &vec![b'x'; (1 << 20) + 1]), "limit");
    assert_eq!(err_kind(json!({"op": "file_text", "path": temp("missing.txt")})), "io");
    assert_eq!(err_kind(json!({"op": "file_text", "path": std::env::temp_dir()})), "invalid");
}

#[test]
fn voice_input_reports_problems_clearly() {
    let info = ok(json!({"op": "voice.available"}));
    assert_eq!(info["languages"], json!(["en", "te", "hi", "sa"]));
    let junk = temp("not-a-model.bin");
    std::fs::write(&junk, b"definitely not whisper").expect("write");
    assert_eq!(err_kind(json!({"op": "voice.model_info", "path": junk})), "invalid");
    assert_eq!(err_kind(json!({"op": "voice.start", "model": junk})), "invalid");
    assert_eq!(err_kind(json!({"op": "voice.status", "session": 999_999})), "invalid");
}

/// Transcribes a WAV file with a real model when one is provided:
/// `AKSHARA_WHISPER_MODEL=ggml-tiny.bin AKSHARA_WHISPER_WAV=jfk.wav cargo test`.
#[test]
fn voice_transcribes_a_file_with_a_real_model() {
    let (Ok(model), Ok(wav)) = (std::env::var("AKSHARA_WHISPER_MODEL"), std::env::var("AKSHARA_WHISPER_WAV")) else {
        eprintln!("skipped: set AKSHARA_WHISPER_MODEL and AKSHARA_WHISPER_WAV");
        return;
    };
    let info = ok(json!({"op": "voice.model_info", "path": model}));
    assert_eq!(info["multilingual"], json!(true));
    let session = ok(json!({"op": "voice.transcribe_file", "model": model, "path": wav, "language": "auto"}))["session"].clone();
    let mut status = Value::Null;
    for _ in 0..1200 {
        status = ok(json!({"op": "voice.status", "session": session}));
        if status["state"] != json!("transcribing") {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }
    assert_eq!(status["state"], json!("done"), "{status}");
    assert!(status["text"].as_str().unwrap_or("").to_lowercase().contains("ask not"), "{status}");
}

// ---- hostile files and slow operations -----------------------------------

const ODF_NS: &str = "xmlns:office='urn:oasis:names:tc:opendocument:xmlns:office:1.0' \
    xmlns:text='urn:oasis:names:tc:opendocument:xmlns:text:1.0' xmlns:draw='urn:oasis:names:tc:opendocument:xmlns:drawing:1.0' \
    xmlns:xlink='http://www.w3.org/1999/xlink' xmlns:svg='urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0'";

/// A text document with one SVG picture.
fn odt_with_svg(name: &str, body: &str) -> String {
    let svg = format!("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='10' height='10'>{body}</svg>");
    let content = format!(
        "<office:document-content {ODF_NS}><office:body><office:text><text:p><draw:frame svg:width='1cm' svg:height='1cm'>\
         <draw:image xlink:href='Pictures/a.svg'/></draw:frame></text:p></office:text></office:body></office:document-content>"
    );
    let mut p = office_odf::Package::new(office_odf::ns::MIME_ODT);
    p.insert("content.xml", content.into_bytes()).expect("content");
    p.insert("Pictures/a.svg", svg.into_bytes()).expect("picture");
    let path = temp(name);
    std::fs::write(&path, p.write().expect("package")).expect("write");
    path
}

/// Runs `work` with the stack size of the app's background threads.
fn on_small_stack<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> T {
    std::thread::Builder::new().stack_size(1 << 20).spawn(work).expect("thread").join().expect("no panic")
}

#[test]
fn hostile_svg_pictures_neither_crash_nor_use_up_the_memory() {
    let rect = "<rect width='9' height='9'/>";
    let chain = |n: usize, k: usize| -> String {
        let links: String = (1..=n)
            .map(|i| format!("<mask id='m{i}'>{}</mask>", format!("<rect width='9' height='9' mask='url(#m{})'/>", i - 1).repeat(k)))
            .collect();
        format!("<mask id='m0'>{rect}</mask>{links}<rect width='9' height='9' mask='url(#m{n})'/>")
    };
    for (i, body) in [
        format!("{}{rect}{}", "<g opacity='.5'>".repeat(1000), "</g>".repeat(1000)),
        chain(20_000, 1),
        chain(9, 10),
    ]
    .into_iter()
    .enumerate()
    {
        let path = odt_with_svg(&format!("hostile{i}.odt"), &body);
        let doc = on_small_stack(move || ok(json!({"op": "open", "path": path})));
        ok(json!({"op": "writer.get", "doc": doc["doc"]}));
    }
}

#[cfg(unix)]
#[test]
fn opening_a_document_never_opens_files_named_in_its_pictures() {
    let pipe = temp("canary");
    let _ = std::fs::remove_file(&pipe);
    assert!(std::process::Command::new("mkfifo").arg(&pipe).status().expect("mkfifo").success());
    // Opening a pipe to write only returns once somebody opens it to read.
    let (send, opened) = std::sync::mpsc::channel();
    let writer = pipe.clone();
    std::thread::spawn(move || send.send(std::fs::OpenOptions::new().write(true).open(writer).is_ok()));
    let path = odt_with_svg("reads.odt", &format!("<image width='5' height='5' xlink:href='{pipe}'/>"));
    let doc = ok(json!({"op": "open", "path": path}));
    ok(json!({"op": "save", "doc": doc["doc"], "path": temp("reads.docx")})); // draws the picture
    assert!(opened.recv_timeout(std::time::Duration::from_millis(500)).is_err(), "the pipe was opened");
    // The pipe itself is not a document either.
    let odt = temp("pipe.odt");
    let _ = std::fs::remove_file(&odt);
    std::fs::rename(&pipe, &odt).expect("rename");
    assert_eq!(err_kind(json!({"op": "open", "path": odt})), "invalid");
}

#[test]
fn hostile_formula_files_do_not_crash() {
    for (i, source) in ["}".repeat(40_000), format!("{}x{}", "{".repeat(20_000), "}".repeat(20_000)), format!("x{}", "^a".repeat(40_000))]
        .into_iter()
        .enumerate()
    {
        let path = temp(&format!("hostile{i}.mml"));
        let text = format!("<math xmlns='http://www.w3.org/1998/Math/MathML'><semantics><mi>x</mi><annotation encoding='StarMath 5.0'>{source}</annotation></semantics></math>");
        std::fs::write(&path, text).expect("write");
        on_small_stack(move || {
            let doc = ok(json!({"op": "open", "path": path}))["doc"].clone();
            // Not parsed here: serde_json refuses the depth that Dart accepts.
            for op in ["math.get", "math.mathml"] {
                let response = akshara::handle(json!({"op": op, "doc": doc}).to_string().as_bytes());
                assert!(response.starts_with(b"{\"ok\":true"), "{op}");
            }
        });
    }
}

#[test]
fn waiting_for_the_network_or_files_does_not_hold_up_other_requests() {
    let server = std::net::TcpListener::bind("127.0.0.1:0").expect("bind");
    let url = format!("http://{}", server.local_addr().expect("address"));
    let waiting = std::thread::spawn(move || call(json!({"op": "ai.models", "url": url})));
    // The request has arrived and is never answered.
    let connection = server.accept().expect("accept");
    let start = std::time::Instant::now();
    ok(json!({"op": "new", "kind": "writer"}));
    assert!(start.elapsed().as_secs() < 2, "took {:?}", start.elapsed());
    assert!(!waiting.is_finished());
    drop(connection);
    assert_eq!(waiting.join().expect("no panic")["ok"], false);
}

#[test]
fn a_failed_save_leaves_the_document_modified() {
    let doc = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    ok(json!({"op": "writer.set_text", "doc": doc, "para": {"block": 0}, "text": "important"}));
    let modified = || ok(json!({"op": "info", "doc": doc}))["modified"].clone();
    assert_eq!(modified(), true);

    // A recovery copy does not count as saving.
    let copy = temp("copy.odt");
    ok(json!({"op": "snapshot", "doc": doc, "path": copy, "info": {"title": "T"}}));
    assert_eq!(modified(), true);
    assert_eq!(std::fs::read_to_string(format!("{copy}.json")).expect("info"), r#"{"title":"T"}"#);
    let restored = ok(json!({"op": "open", "path": copy}))["doc"].clone();
    assert_eq!(ok(json!({"op": "info", "doc": restored}))["modified"], false);
    ok(json!({"op": "mark_modified", "doc": restored}));
    assert_eq!(ok(json!({"op": "info", "doc": restored}))["modified"], true);

    assert_eq!(err_kind(json!({"op": "save", "doc": doc, "path": temp("no-such-folder/x.odt")})), "io");
    assert_eq!(modified(), true);
    assert_eq!(ok(json!({"op": "save", "doc": doc, "path": temp("exported.txt")}))["modified"], true);
    assert_eq!(ok(json!({"op": "save", "doc": doc, "path": temp("saved.odt")}))["modified"], false);
    assert_eq!(modified(), false);
}

#[test]
fn saving_while_editing_never_loses_the_modified_mark() {
    let doc = ok(json!({"op": "new", "kind": "writer"}))["doc"].clone();
    let edit = |n: usize| ok(json!({"op": "writer.set_text", "doc": doc, "para": {"block": 0}, "text": format!("text {n}")}));
    edit(0);
    let path = temp("busy.odt");
    let saver = {
        let (doc, path) = (doc.clone(), path.clone());
        std::thread::spawn(move || {
            for _ in 0..50 {
                ok(json!({"op": "save", "doc": doc, "path": path}));
            }
        })
    };
    let mut n = 0;
    while !saver.is_finished() {
        n += 1;
        edit(n);
    }
    saver.join().expect("no panic");
    edit(n + 1);
    assert_eq!(ok(json!({"op": "info", "doc": doc}))["modified"], true);
    assert_eq!(ok(json!({"op": "save", "doc": doc, "path": path}))["modified"], false);
}

#[test]
fn buffers_are_aligned_and_the_length_need_not_be() {
    for len in [1, 8, 100, 4097] {
        let p = akshara_alloc(len);
        assert_eq!(p as usize % 16, 0);
        #[allow(unsafe_code)]
        unsafe {
            akshara_free(p, len)
        };
    }
    assert!(akshara_alloc(0).is_null());
    assert!(akshara_alloc(usize::MAX).is_null());
    let mut space = [0u8; 24];
    let request = br#"{"op":"version"}"#;
    #[allow(unsafe_code)]
    unsafe {
        let out_len = space.as_mut_ptr().add(1).cast::<usize>();
        let out = akshara_call(request.as_ptr(), request.len(), out_len);
        let len = out_len.read_unaligned();
        assert!(std::slice::from_raw_parts(out, len).starts_with(b"{\"ok\":true"));
        akshara_free(out, len);
    }
}

#[test]
fn unsigned_releases_are_refused() {
    assert!(ok(json!({"op": "release.signed"})).is_boolean());
    for notes in ["", "## What's new", include_str!("../../release/tests/data/good.txt")] {
        assert_eq!(err_kind(json!({"op": "release.verify", "notes": notes})), "invalid");
        assert_eq!(err_kind(json!({"op": "release.check_file", "notes": notes, "path": temp("x")})), "invalid");
    }
}

#[test]
fn writer_ranges() {
    let doc = ok(json!({"op": "new_markdown", "text": "one\n\ntwo\n\nthree"}))["doc"].as_u64().expect("doc");
    let (from, to) = (json!({"para": {"block": 0}, "at": 1}), json!({"para": {"block": 2}, "at": 2}));
    let text = ok(json!({"op": "writer.copy", "doc": doc, "from": from, "to": to}));
    assert_eq!(text, json!("ne\ntwo\nth"));
    ok(json!({"op": "writer.format_range", "doc": doc, "from": from, "to": to,
        "patch": {"bold": true}, "kind": {"kind": "bullet", "level": 0}, "align": "center", "delta": 1}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["blocks"][2]["kind"], "bullet");
    assert_eq!(got["blocks"][2]["level"], 1);
    assert_eq!(got["blocks"][0]["runs"][1]["bold"], true);
    ok(json!({"op": "writer.replace_parts", "doc": doc,
        "parts": [{"para": {"block": 1}, "start": 0, "end": 3, "text": "2"}]}));
    let end = ok(json!({"op": "writer.replace_range", "doc": doc, "from": from, "to": to, "text": "X\nY"}));
    assert_eq!(end, json!({"para": {"block": 1}, "at": 1}));
    let back = json!({"op": "writer.replace_range", "doc": doc, "from": to, "to": from, "text": ""});
    assert_eq!(err_kind(back), "invalid");
    let end = ok(json!({"op": "writer.replace_range", "doc": doc, "all": true, "text": ""}));
    assert_eq!(end, json!({"para": {"block": 0}, "at": 0}));

    // Formatted into another document (with Windows line breaks), plain
    // when the clipboard holds something else.
    let md = "# Head\n\n- **bold** item";
    let src = ok(json!({"op": "new_markdown", "text": md}))["doc"].as_u64().expect("doc");
    let (from, to) = (json!({"para": {"block": 0}, "at": 0}), json!({"para": {"block": 1}, "at": 9}));
    let text = ok(json!({"op": "writer.copy", "doc": src, "from": from, "to": to, "all": true}));
    assert_eq!(text, json!("Head\nbold item"));
    ok(json!({"op": "close", "doc": src}));
    ok(json!({"op": "writer.paste", "doc": doc, "from": from, "to": from, "text": "Head\r\nbold item"}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["blocks"][0]["kind"], "heading");
    assert_eq!(got["blocks"][1]["kind"], "bullet");
    assert_eq!(got["blocks"][1]["runs"][0]["bold"], true);
    ok(json!({"op": "writer.paste", "doc": doc, "all": true, "text": "other"}));
    let got = ok(json!({"op": "writer.get", "doc": doc}));
    assert_eq!(got["blocks"][0]["kind"], "normal");
    assert_eq!(got["blocks"][0]["runs"][0]["text"], "other");
    ok(json!({"op": "close", "doc": doc}));
}
