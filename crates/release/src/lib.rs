//! Checks that a release of Akshara was signed by its maintainers.
//!
//! Releases are published on GitHub, so whoever takes over the GitHub account
//! can replace the files, their checksums and the release notes. The
//! maintainers therefore sign a *manifest* on their own computer, with a key
//! that is never on GitHub ([`PUBLIC_KEYS`] holds the public part):
//!
//! ```text
//! Akshara release 0.3.7
//! <64 hexadecimal digits of SHA-256>  akshara-0.3.7-linux-x64.tar.gz
//! ...
//! ```
//!
//! The manifest and its minisign signature are part of the release notes
//! ([`BEGIN`] … [`END`]), so one request is enough to check a release. The
//! version is only taken from the signed manifest. [`Release::check_file`]
//! checks a downloaded file.

use minisign_verify::{PublicKey, Signature};
use sha2::{Digest, Sha256};
use std::fmt;
use std::io::Read;
use std::path::Path;

/// The keys that may sign releases; `#` starts a comment line.
pub const PUBLIC_KEYS: &str = include_str!("../release-keys.pub");

/// The line before the manifest.
pub const BEGIN: &str = "-----BEGIN AKSHARA RELEASE-----";
/// The line between the manifest and its signature.
pub const SIGNATURE: &str = "-----AKSHARA RELEASE SIGNATURE-----";
/// The line after the signature.
pub const END: &str = "-----END AKSHARA RELEASE-----";

/// Longest release notes, most files, and largest file that are accepted.
const MAX_NOTES: usize = 1 << 20;
const MAX_FILES: usize = 100;
const MAX_FILE_SIZE: u64 = 4 << 30;

/// Why a release or a file is not accepted.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Error {
    /// This build of Akshara contains no (usable) public key.
    NoKey,
    /// The release is not signed, or not by one of the keys.
    NotSigned,
    /// It is signed but the manifest is malformed.
    Malformed,
    /// The file does not belong to the release, or was changed.
    WrongFile,
    /// The file cannot be read.
    Io(String),
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Error::NoKey => "this build of Akshara has no key to check signatures with",
            Error::NotSigned => "the release is not signed by the makers of Akshara",
            Error::Malformed => "the signed description of the release is damaged",
            Error::WrongFile => "this file is not part of the signed release",
            Error::Io(e) => e,
        })
    }
}

impl std::error::Error for Error {}

/// A release whose signature is valid.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Release {
    version: String,
    files: Vec<(String, [u8; 32])>,
}

/// The keys in `text`; `None` if any line is not a key, so that a mistake
/// does not go unnoticed.
fn parse_keys(text: &str) -> Option<Vec<PublicKey>> {
    let lines = text.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#'));
    lines.map(|l| PublicKey::from_base64(l).ok()).collect()
}

/// Whether this build contains valid keys.
pub fn has_keys() -> bool {
    parse_keys(PUBLIC_KEYS).is_some_and(|k| !k.is_empty())
}

/// Finds and checks the signed manifest in release notes, with the keys
/// built into Akshara.
pub fn verify(notes: &str) -> Result<Release, Error> {
    verify_with(notes, PUBLIC_KEYS)
}

/// Like [`verify`], with other keys (for tests and the signing script).
pub fn verify_with(notes: &str, keys: &str) -> Result<Release, Error> {
    let keys = parse_keys(keys).filter(|k| !k.is_empty()).ok_or(Error::NoKey)?;
    if notes.len() > MAX_NOTES {
        return Err(Error::NotSigned);
    }
    // GitHub may change the line ends of release notes.
    let notes = notes.replace("\r\n", "\n");
    let (manifest, signature) = signed_part(&notes).ok_or(Error::NotSigned)?;
    let signature = Signature::decode(signature).map_err(|_| Error::NotSigned)?;
    // `false`: only the current signature format.
    if !keys.iter().any(|k| k.verify(manifest.as_bytes(), &signature, false).is_ok()) {
        return Err(Error::NotSigned);
    }
    parse_manifest(manifest).ok_or(Error::Malformed)
}

/// The manifest and the signature. Each marker must be a line of its own
/// and appear exactly once, so that there is only one way to read the notes.
fn signed_part(notes: &str) -> Option<(&str, &str)> {
    if [BEGIN, SIGNATURE, END].iter().any(|m| notes.matches(m).count() != 1) {
        return None;
    }
    let (before, rest) = notes.split_once(&format!("{BEGIN}\n"))?;
    let (manifest, rest) = rest.split_once(&format!("{SIGNATURE}\n"))?;
    let (signature, after) = rest.split_once(END)?;
    let whole_lines = (before.is_empty() || before.ends_with('\n'))
        && manifest.ends_with('\n')
        && signature.ends_with('\n')
        && (after.is_empty() || after.starts_with('\n'));
    whole_lines.then_some((manifest, signature))
}

fn is_version(text: &str) -> bool {
    let parts: Vec<&str> = text.split('.').collect();
    parts.len() == 3
        && parts.iter().all(|p| {
            (1..=5).contains(&p.len()) && p.bytes().all(|b| b.is_ascii_digit()) && (p.len() == 1 || !p.starts_with('0'))
        })
}

fn parse_hash(hex: &str) -> Option<[u8; 32]> {
    if hex.len() != 64 || !hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let mut out = [0; 32];
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&hex[2 * i..2 * i + 2], 16).ok()?;
    }
    Some(out)
}

fn parse_manifest(manifest: &str) -> Option<Release> {
    let mut lines = manifest.strip_suffix('\n')?.split('\n');
    let version = lines.next()?.strip_prefix("Akshara release ").filter(|v| is_version(v))?;
    let prefix = format!("akshara-{version}-");
    let mut files: Vec<(String, [u8; 32])> = Vec::new();
    for line in lines {
        let (hash, name) = line.split_once("  ")?;
        let valid = name.starts_with(&prefix)
            && name.len() <= 100
            && name.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'));
        if !valid || files.len() >= MAX_FILES || files.iter().any(|(n, _)| n == name) {
            return None;
        }
        files.push((name.to_owned(), parse_hash(hash)?));
    }
    (!files.is_empty()).then(|| Release { version: version.to_owned(), files })
}

impl Release {
    /// The version, such as `0.3.7`.
    pub fn version(&self) -> &str {
        &self.version
    }

    /// The names of its files.
    pub fn files(&self) -> impl Iterator<Item = &str> {
        self.files.iter().map(|(name, _)| name.as_str())
    }

    /// Checks that a file has exactly the content of one of the release's
    /// files and returns that file's name. The name of the checked file does
    /// not matter: browsers change it, for example to `akshara (1).exe`.
    pub fn check_file(&self, path: &Path) -> Result<&str, Error> {
        let io = |e: std::io::Error| Error::Io(e.to_string());
        let meta = std::fs::metadata(path).map_err(io)?;
        if !meta.is_file() || meta.len() > MAX_FILE_SIZE {
            return Err(Error::WrongFile);
        }
        let mut file = std::fs::File::open(path).map_err(io)?.take(MAX_FILE_SIZE + 1);
        let mut hasher = Sha256::new();
        let mut buffer = vec![0; 1 << 16];
        loop {
            match file.read(&mut buffer) {
                Ok(0) => break,
                Ok(n) => hasher.update(&buffer[..n]),
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
                Err(e) => return Err(io(e)),
            }
        }
        let hash = hasher.finalize();
        self.files.iter().find(|(_, h)| h[..] == hash[..]).map(|(name, _)| name.as_str()).ok_or(Error::WrongFile)
    }
}
