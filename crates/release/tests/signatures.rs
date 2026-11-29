//! Real signatures made with throwaway keys (`tests/data`).

use office_release::{verify, verify_with, Error, BEGIN, END, SIGNATURE};

const KEYS: &str = include_str!("data/keys.pub");
const GOOD: &str = include_str!("data/good.txt");

#[test]
fn a_signed_release_is_accepted() {
    for notes in [GOOD.to_owned(), GOOD.replace('\n', "\r\n"), format!("{GOOD}\nMore notes.")] {
        let release = verify_with(&notes, KEYS).expect("valid");
        assert_eq!(release.version(), "0.3.7");
        assert_eq!(release.files().collect::<Vec<_>>(), ["akshara-0.3.7-linux-x64.tar.gz", "akshara-0.3.7-windows-x64-setup.exe"]);
    }
    assert!(verify_with(include_str!("data/backup_key.txt"), KEYS).is_ok(), "the backup key");
    // The part that the app keeps (signedPart in update_check.dart).
    let part = &GOOD[GOOD.find(BEGIN).expect("begin")..GOOD.find(END).expect("end") + END.len()];
    assert!(verify_with(part, KEYS).is_ok());
}

#[test]
fn other_keys_and_unsigned_releases_are_refused() {
    assert_eq!(verify_with(include_str!("data/other_key.txt"), KEYS), Err(Error::NotSigned));
    assert_eq!(verify_with(GOOD, include_str!("data/other.pub")), Err(Error::NotSigned));
    for notes in ["", "## What's new", BEGIN, &format!("{BEGIN}\n{SIGNATURE}\n{END}\n")] {
        assert_eq!(verify_with(notes, KEYS), Err(Error::NotSigned), "{notes}");
    }
    assert_eq!(verify_with(&"x".repeat(2 << 20), KEYS), Err(Error::NotSigned));
}

#[test]
fn no_key_or_a_damaged_key_accepts_nothing() {
    for keys in ["", "# only a comment\n", "not a key", &format!("{KEYS}\nRWdamaged\n")] {
        assert_eq!(verify_with(GOOD, keys), Err(Error::NoKey), "{keys}");
    }
    // Whatever is built in, the test keys must never be.
    assert!(verify(GOOD).is_err());
    for line in KEYS.lines().filter(|l| l.starts_with("RW")) {
        assert!(!office_release::PUBLIC_KEYS.contains(line));
    }
}

#[test]
fn any_change_to_the_signed_part_is_noticed() {
    let start = GOOD.find(BEGIN).expect("begin") + BEGIN.len() + 1;
    let manifest_end = GOOD.find(SIGNATURE).expect("signature");
    for i in start..manifest_end {
        let mut bytes = GOOD.as_bytes().to_vec();
        bytes[i] ^= 1;
        let changed = String::from_utf8(bytes).expect("still ASCII");
        assert!(verify_with(&changed, KEYS).is_err(), "byte {i}");
    }
    for (old, new) in [
        ("0.3.7", "0.3.8"),
        ("trusted comment: test good", "trusted comment: test evil"),
        ("RUT", "RUS"),
    ] {
        assert!(verify_with(&GOOD.replace(old, new), KEYS).is_err(), "{new}");
    }
}

#[test]
fn there_is_only_one_way_to_read_the_notes() {
    // A second signed part, even a valid one, or markers inside a line.
    assert!(verify_with(&format!("{GOOD}{GOOD}"), KEYS).is_err());
    assert!(verify_with(&format!("{BEGIN}\n{GOOD}"), KEYS).is_err());
    assert!(verify_with(&GOOD.replace(BEGIN, &format!("> {BEGIN}")), KEYS).is_err());
    assert!(verify_with(&GOOD.replace(END, &format!("{END} x")), KEYS).is_err());
    assert!(verify_with(&GOOD.replace(SIGNATURE, ""), KEYS).is_err());
}

#[test]
fn malformed_manifests_are_refused_even_if_signed() {
    for (name, notes) in [
        ("no files", include_str!("data/bad_no_files.txt")),
        ("version", include_str!("data/bad_version.txt")),
        ("leading zero", include_str!("data/bad_leading_zero.txt")),
        ("path", include_str!("data/bad_path.txt")),
        ("other version", include_str!("data/bad_other_version.txt")),
        ("hash", include_str!("data/bad_hash.txt")),
        ("upper case hash", include_str!("data/bad_upper_hash.txt")),
        ("twice", include_str!("data/bad_twice.txt")),
        ("product", include_str!("data/bad_product.txt")),
    ] {
        assert_eq!(verify_with(notes, KEYS), Err(Error::Malformed), "{name}");
    }
}

#[test]
fn downloaded_files_are_checked_by_content() {
    let dir = std::env::temp_dir().join(format!("office-release-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("mkdir");
    let release = verify_with(GOOD, KEYS).expect("valid");
    let file = dir.join("setup (1).exe");
    std::fs::write(&file, "windows setup\n").expect("write");
    assert_eq!(release.check_file(&file), Ok("akshara-0.3.7-windows-x64-setup.exe"));
    std::fs::write(&file, "windows setup!\n").expect("write");
    assert_eq!(release.check_file(&file), Err(Error::WrongFile));
    assert_eq!(release.check_file(&dir), Err(Error::WrongFile));
    assert!(matches!(release.check_file(&dir.join("missing")), Err(Error::Io(_))));
    std::fs::remove_dir_all(&dir).expect("cleanup");
}
