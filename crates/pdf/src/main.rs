//! `akshara-pdf` reads a PDF file for the app, which starts it for each call,
//! so that a crafted file can only end this program and never the app:
//!
//! ```text
//! akshara-pdf count             the number of pages
//! akshara-pdf text FIRST LAST   the text of these pages (from 1)
//! akshara-pdf page N SIDE       a PNG picture whose longer side has SIDE pixels
//! ```
//!
//! The file comes from standard input and the result goes to standard
//! output. Pages of text are separated by form feeds and start with "?" if
//! their text is missing or may be wrong, or else with "+". This program opens no
//! files, so it needs no names of any. On an error it writes why to standard
//! error and ends with code 2. Any other code means that it crashed, for
//! example because it needed more than [`MAX_MEMORY`], or that it took longer
//! than [`MAX_TIME`]. The app ends it earlier, but may itself have ended.

// No console window.
#![cfg_attr(windows, windows_subsystem = "windows")]

use std::alloc::System;
use std::io::{Read, Write};
use std::process::ExitCode;
use std::time::Duration;

use cap::Cap;
use office_odf::{OdfError, Result};

/// The most memory the program can use, without the stack: the largest file
/// and 1 GiB to work with. A request for more ends it. (The limit is only
/// exact with one working thread; the watchdog only sleeps.)
const MAX_MEMORY: usize = (1 << 30) + office_pdf::MAX_FILE as usize;

/// The longest time the program runs: a bit longer than the app waits
/// (2 minutes), so that it never goes on forever without the app.
const MAX_TIME: Duration = Duration::from_secs(150);

#[global_allocator]
static ALLOCATOR: Cap<System> = Cap::new(System, MAX_MEMORY);

fn main() -> ExitCode {
    // A panic becomes an error; its message would only be confusing.
    std::panic::set_hook(Box::new(|_| {}));
    let watchdog = std::thread::Builder::new().name("watchdog".into()).spawn(|| {
        std::thread::sleep(MAX_TIME);
        std::process::exit(3);
    });
    if let Err(e) = watchdog {
        let _ = write!(std::io::stderr(), "{e}");
        return ExitCode::from(2);
    }
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args).and_then(|out| Ok(std::io::stdout().write_all(&out)?)) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            let _ = write!(std::io::stderr(), "{e}");
            ExitCode::from(2)
        }
    }
}

fn run(args: &[String]) -> Result<Vec<u8>> {
    let usage = || OdfError::invalid("usage: akshara-pdf count | text FIRST LAST | page N SIDE < FILE");
    let number = |i: usize| args.get(i).and_then(|a| a.parse::<u32>().ok()).ok_or_else(usage);
    Ok(match (args.first().map(String::as_str), args.len()) {
        (Some("count"), 1) => office_pdf::page_count(input()?)?.to_string().into_bytes(),
        (Some("text"), 3) => {
            let (first, last) = (number(1)?, number(2)?);
            // Control characters such as form feeds are never part of the text.
            let pages = office_pdf::text(input()?, first as usize, Some(last as usize))?.pages;
            let pages: Vec<String> = pages.iter().map(|p| format!("{}{}", if p.unsure { '?' } else { '+' }, p.text)).collect();
            pages.join("\u{c}").into_bytes()
        }
        (Some("page"), 3) => {
            let (page, side) = (number(1)?, number(2)?);
            office_pdf::page_png(input()?, page as usize, side)?
        }
        _ => return Err(usage()),
    })
}

/// The file. A byte more than allowed is enough to refuse it.
fn input() -> Result<Vec<u8>> {
    let mut data = Vec::new();
    std::io::stdin().lock().take(office_pdf::MAX_FILE + 1).read_to_end(&mut data)?;
    // It can have room for twice as much.
    data.shrink_to_fit();
    Ok(data)
}
