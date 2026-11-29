//! # office-odf
//!
//! The shared foundation of the Akshara office suite: hardened reading and
//! writing of OpenDocument packages.
//!
//! An OpenDocument file (`.odt`, `.ods`, `.odf`, ...) is a ZIP archive that
//! holds a few XML streams. This crate provides:
//!
//! * [`Package`]: the ZIP container, with defensive limits on reading and
//!   deterministic output on writing;
//! * [`xml`]: a strict, non-recursive XML parser (no DTDs, no entity
//!   expansion) producing a namespace-normalised tree, and an escaping writer;
//! * [`Limits`]: the resource limits applied to untrusted input;
//! * [`Metadata`]: `meta.xml` support;
//! * [`util`]: colours, lengths and UTF-16 offset helpers.
//!
//! The crate contains no `unsafe` code.
//!
//! ```
//! use office_odf::{ns, Limits, Package};
//!
//! let mut package = Package::new(ns::MIME_ODT);
//! package.insert("content.xml", b"<doc/>".to_vec()).unwrap();
//! let bytes = package.write().unwrap();
//!
//! let reread = Package::read(&bytes, &Limits::default()).unwrap();
//! assert_eq!(reread.mimetype(), ns::MIME_ODT);
//! let root = reread.require_xml("content.xml", &Limits::default()).unwrap();
//! assert_eq!(root.name, "doc");
//! ```

mod error;
mod limits;
pub mod meta;
pub mod ns;
pub mod ooxml;
mod package;
pub mod util;
pub mod xml;

pub use error::{OdfError, Result};
pub use limits::Limits;
pub use meta::Metadata;
pub use package::{Package, MANIFEST_PATH};
pub use util::Rgb;
pub use xml::{Element, Name, Node, XmlWriter};

/// Reads a whole file, refusing files larger than [`Limits::max_archive_size`]
/// before allocating memory for them, and anything that is not a regular file
/// (reading a device or a pipe may never end).
pub fn read_file_limited(path: &std::path::Path, limits: &Limits) -> Result<Vec<u8>> {
    use std::io::Read;
    let meta = std::fs::metadata(path)?;
    if !meta.is_file() {
        return Err(OdfError::invalid("this is not a regular file"));
    }
    let too_large = |len: u64| OdfError::limit(format!("file is {len} bytes, limit is {}", limits.max_archive_size));
    if meta.len() > limits.max_archive_size {
        return Err(too_large(meta.len()));
    }
    // The file may grow while it is read.
    let mut data = Vec::with_capacity(meta.len() as usize);
    std::fs::File::open(path)?.take(limits.max_archive_size.saturating_add(1)).read_to_end(&mut data)?;
    if data.len() as u64 > limits.max_archive_size {
        return Err(too_large(data.len() as u64));
    }
    Ok(data)
}

/// Writes a file atomically: the data goes to a temporary sibling first and is
/// renamed over the target, so a crash or full disk never leaves a truncated
/// document behind.
///
/// * A symbolic link stays one; the file it points to is replaced.
/// * An existing file keeps its permissions (and group, or else the group
///   loses access), and a read-only one is not replaced.
/// * The temporary file is always a new file, never one (or a link) that
///   somebody else put there, and is private until it is complete.
pub fn write_file_atomic(path: &std::path::Path, data: &[u8]) -> Result<()> {
    write_atomic(path, data, false)
}

/// Like [`write_file_atomic`], but only the user can read the file (on
/// Unix; elsewhere the folder's access rights apply).
pub fn write_private_file(path: &std::path::Path, data: &[u8]) -> Result<()> {
    write_atomic(path, data, true)
}

fn write_atomic(path: &std::path::Path, data: &[u8], private: bool) -> Result<()> {
    use std::io::{Error, ErrorKind, Write};
    let path = resolve_links(path)?;
    if path.file_name().is_none() {
        return Err(OdfError::invalid("target path has no file name"));
    }
    let existing = match std::fs::metadata(&path) {
        Ok(meta) if !meta.is_file() => return Err(OdfError::invalid("the target is not a regular file")),
        Ok(meta) if meta.permissions().readonly() => {
            return Err(Error::new(ErrorKind::PermissionDenied, "the file is read-only").into());
        }
        Ok(meta) => Some(meta),
        Err(e) if e.kind() == ErrorKind::NotFound => None,
        Err(e) => return Err(e.into()),
    };
    let dir = path.parent().filter(|p| !p.as_os_str().is_empty()).unwrap_or(std::path::Path::new("."));
    let (tmp, mut file) = create_temporary(dir, private || existing.is_some())?;
    let result = (|| -> Result<()> {
        file.write_all(data)?;
        if let Some(meta) = existing.as_ref().filter(|_| !private) {
            copy_access(meta, &file)?;
        }
        file.sync_all()?;
        drop(file);
        std::fs::rename(&tmp, &path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    // Make the rename itself durable, where folders can be synced.
    #[cfg(unix)]
    if result.is_ok() {
        if let Ok(dir) = std::fs::File::open(dir) {
            let _ = dir.sync_all();
        }
    }
    result
}

/// Follows symbolic links, also to a file that does not exist yet.
fn resolve_links(path: &std::path::Path) -> Result<std::path::PathBuf> {
    let mut path = path.to_path_buf();
    for _ in 0..40 {
        match std::fs::symlink_metadata(&path) {
            Ok(meta) if meta.file_type().is_symlink() => {
                let target = std::fs::read_link(&path)?;
                // An absolute target replaces the whole path.
                path = path.parent().unwrap_or(std::path::Path::new("")).join(target);
            }
            _ => return Ok(path),
        }
    }
    Err(OdfError::invalid("too many symbolic links"))
}

fn create_temporary(dir: &std::path::Path, private: bool) -> Result<(std::path::PathBuf, std::fs::File)> {
    use std::hash::{BuildHasher, Hasher};
    let mut options = std::fs::OpenOptions::new();
    // `create_new` neither follows a link nor opens an existing file.
    options.write(true).create_new(true);
    #[cfg(unix)]
    if private {
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    }
    #[cfg(not(unix))]
    let _ = private;
    let mut attempts = 0;
    loop {
        // Randomly seeded for every call.
        let random = std::collections::hash_map::RandomState::new().build_hasher().finish();
        let tmp = dir.join(format!(".akshara-{random:016x}.tmp"));
        match options.open(&tmp) {
            Ok(file) => return Ok((tmp, file)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists && attempts < 16 => attempts += 1,
            Err(e) => return Err(e.into()),
        }
    }
}

/// Gives `file` the permissions of the file it will replace.
#[cfg(unix)]
fn copy_access(old: &std::fs::Metadata, file: &std::fs::File) -> Result<()> {
    use std::os::unix::fs::{fchown, MetadataExt, PermissionsExt};
    let mut mode = old.mode() & 0o777;
    if file.metadata()?.gid() != old.gid() && fchown(file, None, Some(old.gid())).is_err() {
        // The new file belongs to another group, which had no access.
        mode &= !0o070;
    }
    match file.set_permissions(std::fs::Permissions::from_mode(mode)) {
        // Some file systems (FAT, some network drives) have no permissions.
        Err(e) if matches!(e.kind(), std::io::ErrorKind::Unsupported | std::io::ErrorKind::PermissionDenied) => Ok(()),
        other => Ok(other?),
    }
}

#[cfg(not(unix))]
fn copy_access(_old: &std::fs::Metadata, _file: &std::fs::File) -> Result<()> {
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn atomic_write_and_limited_read() {
        let dir = std::env::temp_dir().join(format!("office-odf-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("mkdir");
        let path = dir.join("doc.bin");
        write_file_atomic(&path, b"hello").expect("write");
        write_file_atomic(&path, b"hello again").expect("overwrite");
        assert_eq!(read_file_limited(&path, &Limits::default()).expect("read"), b"hello again");
        let limits = Limits { max_archive_size: 3, ..Limits::default() };
        assert!(matches!(read_file_limited(&path, &limits), Err(OdfError::Limit(_))));
        assert_eq!(std::fs::read_dir(&dir).expect("ls").count(), 1, "no temp files left behind");
        std::fs::remove_dir_all(&dir).expect("cleanup");
        assert!(read_file_limited(&path, &Limits::default()).is_err());
    }

    #[cfg(unix)]
    #[test]
    fn saving_keeps_permissions_and_links() {
        use std::os::unix::fs::{symlink, PermissionsExt};
        let dir = std::env::temp_dir().join(format!("office-odf-access-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("mkdir");
        let mode = |p: &std::path::Path| std::fs::metadata(p).expect("metadata").permissions().mode() & 0o777;
        let set = |p: &std::path::Path, m| std::fs::set_permissions(p, std::fs::Permissions::from_mode(m)).expect("chmod");

        let path = dir.join("private.odt");
        for m in [0o600, 0o640, 0o664] {
            std::fs::write(&path, b"old").expect("write");
            set(&path, m);
            write_file_atomic(&path, b"new").expect("save");
            assert_eq!((mode(&path), std::fs::read(&path).expect("read")), (m, b"new".to_vec()));
        }
        write_private_file(&path, b"mine").expect("save");
        assert_eq!(mode(&path), 0o600);

        // Through a chain of relative links, also to a missing file.
        symlink("private.odt", dir.join("one")).expect("link");
        symlink(dir.join("one"), dir.join("two")).expect("link");
        symlink("later.odt", dir.join("dangling")).expect("link");
        write_file_atomic(&dir.join("two"), b"linked").expect("save");
        write_file_atomic(&dir.join("dangling"), b"created").expect("save");
        assert_eq!(std::fs::read(&path).expect("read"), b"linked");
        assert_eq!(std::fs::read(dir.join("later.odt")).expect("read"), b"created");
        for link in ["one", "two", "dangling"] {
            assert!(std::fs::symlink_metadata(dir.join(link)).expect("metadata").file_type().is_symlink());
        }
        symlink("loop", dir.join("loop")).expect("link");
        assert!(write_file_atomic(&dir.join("loop"), b"x").is_err());

        // Read-only files and things that are not files are left alone.
        set(&path, 0o444);
        assert!(write_file_atomic(&path, b"x").is_err());
        assert_eq!(std::fs::read(&path).expect("read"), b"linked");
        assert!(write_file_atomic(&dir, b"x").is_err());
        assert!(read_file_limited(&dir, &Limits::default()).is_err());
        assert!(read_file_limited(std::path::Path::new("/dev/zero"), &Limits::default()).is_err());

        // The longest allowed file name leaves no room for a suffix.
        write_file_atomic(&dir.join("n".repeat(255)), b"x").expect("long name");
        let left = std::fs::read_dir(&dir).expect("ls").filter_map(|e| e.ok()).filter(|e| e.file_name().to_string_lossy().contains(".tmp")).count();
        assert_eq!(left, 0, "no temporary files are left behind");
        std::fs::remove_dir_all(&dir).expect("cleanup");
    }
}
