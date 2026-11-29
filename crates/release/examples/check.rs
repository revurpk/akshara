//! Checks release notes, and files, like Akshara does. Used by
//! `scripts/sign-release.sh` and the release workflow:
//!
//! ```text
//! check --keys                    is there a valid public key?
//! check NOTES.md [FILE...]        is it signed, and do the files belong to it?
//! ```

use std::path::Path;
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match run(&args) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::FAILURE
        }
    }
}

fn run(args: &[String]) -> Result<(), String> {
    let (first, files) = args.split_first().ok_or("usage: check --keys | check NOTES.md [FILE...]")?;
    if first == "--keys" {
        return if office_release::has_keys() { Ok(()) } else { Err(office_release::Error::NoKey.to_string()) };
    }
    let notes = std::fs::read_to_string(first).map_err(|e| format!("{first}: {e}"))?;
    let release = office_release::verify(&notes).map_err(|e| e.to_string())?;
    println!("Akshara {} is signed ({} files).", release.version(), release.files().count());
    for file in files {
        let name = release.check_file(Path::new(file)).map_err(|e| format!("{file}: {e}"))?;
        println!("genuine: {name}");
    }
    Ok(())
}
