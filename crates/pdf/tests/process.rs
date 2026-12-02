//! Runs the program `akshara-pdf` as the app does.

use std::io::Write;
use std::process::{Command, Output, Stdio};

fn run(args: &[&str], file: &[u8]) -> Output {
    let mut child = Command::new(env!("CARGO_BIN_EXE_akshara-pdf"))
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("start");
    // Fails if the program ends before it has read everything.
    let _ = child.stdin.take().expect("stdin").write_all(file);
    child.wait_with_output().expect("wait")
}

/// A page for each content, a stream with its dictionary entries.
fn pdf(pages: &[(&str, &[u8])]) -> Vec<u8> {
    let kids: String = (0..pages.len()).map(|i| format!("{} 0 R ", 10 + 2 * i)).collect();
    let mut out = format!(
        "%PDF-1.7\n1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj\n\
         2 0 obj <</Type/Pages/Kids[{kids}]/Count {}/MediaBox[0 0 200 100]/Resources<</Font<</F1 3 0 R>>>>>> endobj\n\
         3 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica>> endobj\n",
        pages.len()
    )
    .into_bytes();
    for (i, (entries, content)) in pages.iter().enumerate() {
        let n = 10 + 2 * i;
        out.extend(format!("{n} 0 obj <</Type/Page/Parent 2 0 R/Contents {} 0 R>> endobj\n", n + 1).bytes());
        out.extend(format!("{} 0 obj <</Length {}{entries}>> stream\n", n + 1, content.len()).bytes());
        out.extend(*content);
        out.extend(b"\nendstream endobj\n");
    }
    out.extend(b"trailer <</Root 1 0 R>>\n%%EOF\n");
    out
}

#[test]
fn results_and_errors() {
    let file = pdf(&[("", b"BT /F1 12 Tf 20 50 Td (one) Tj ET"), ("", b""), ("", b"BT /F1 12 Tf 20 50 Td (three) Tj ET")]);
    for (args, out) in [(&["count"][..], "3"), (&["text", "1", "3"], "+one\u{c}+\u{c}+three"), (&["text", "3", "3"], "+three")] {
        let r = run(args, &file);
        assert!(r.status.success() && r.stderr.is_empty(), "{r:?}");
        assert_eq!(String::from_utf8_lossy(&r.stdout), out);
    }
    assert!(run(&["page", "1", "100"], &file).stdout.starts_with(b"\x89PNG"));
    let bad: [(&[&str], &[u8]); 6] =
        [(&["count"], b"hello"), (&["page", "4", "100"], &file), (&["page", "1", "-1"], &file), (&["text", "0", "1"], &file), (&["other"], &file), (&[], &file)];
    for (args, file) in bad {
        let r = run(args, file);
        assert_eq!(r.status.code(), Some(2), "{args:?}: {r:?}");
        assert!(r.stdout.is_empty() && !r.stderr.is_empty(), "{args:?}: {r:?}");
    }
}

#[test]
fn a_file_that_needs_too_much_memory_only_ends_this_program() {
    // 20 MB that become 1.3 GB: each pair is 128 times the same byte. Most
    // computers have that much memory, so it is the limit that ends this.
    let file = pdf(&[("/Filter/RunLengthDecode", &[0x81, b' '].repeat(10 << 20))]);
    assert_eq!(run(&["count"], &file).stdout, b"1", "the pages are not read yet");
    for args in [&["text", "1", "1"][..], &["page", "1", "100"]] {
        let r = run(args, &file);
        assert!(!r.status.success() && r.status.code() != Some(2) && r.stdout.is_empty(), "{:?}", r.status);
    }
}
