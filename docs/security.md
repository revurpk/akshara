# Security model

Office documents arrive from email, chat and downloads, so every document is
treated as **hostile input**. This page describes the threats Akshara
defends against and how.

## Threats and defences

| Threat | Defence |
|---|---|
| Memory corruption in parsers (the classic office-suite RCE) | All parsing is safe Rust; `unsafe_code = "forbid"` in every core crate. The only `unsafe` code is the 3-function C ABI (`crates/ffi/src/lib.rs`) with documented contracts. |
| XML entity expansion ("billion laughs"), external entities (XXE) | The XML parser rejects every `<!DOCTYPE>` and declaration; only the 5 predefined entities and numeric references exist. |
| Stack exhaustion from deep nesting | The XML parser is iterative. Element depth (256), node count, attributes, formula depth (64), formula length, and StarMath depth (96) are all bounded. Recalculation uses an explicit stack. |
| ZIP bombs | Archive size, entry count, per-entry and total uncompressed size, and compression ratio are checked against the directory **and enforced while inflating** (the declared sizes are never trusted). |
| Path traversal ("zip slip") | Nothing is ever extracted to disk. Entry names are still validated (`..`, absolute paths, drive letters and backslashes are rejected). |
| Spreadsheet "cell bombs" (`number-columns-repeated="4000000000"`) | Materialised cells are capped (4 million by default); style-only runs over 64 cells are not materialised; rows and columns beyond the sheet are dropped. |
| Formula denial of service (`REPT("x";1E9)`, self-doubling `&`) | Text results are capped at 1 MiB; bulk operations at 1 million cells. Circular references are detected (`Err:522`), never looped. |
| Hostile pictures | The format is sniffed from the content; size (32 MiB), sides (30,000 px) and raster pixel count (64 megapixels, so decoding cannot exhaust memory) are checked before a picture is accepted. SVG goes through `crates/draw/src/svg.rs` only (next row); it never reads files or network paths named in a picture, nor pictures nested in it. Raster pictures are decoded by Flutter's engine. |
| SVG that overflows the stack or uses up the memory (nothing can catch either) | usvg converts SVG recursively and does not limit chains of references (patterns, markers, masks, clip paths, `feImage`, `use`), which can also multiply: a few kilobytes are enough for billions of shapes. Before usvg sees a picture, a check that does not recurse computes upper bounds for its depth and for its size with every reference followed (also through CSS, inheritance, templates and repeated ids, and for markers at every vertex), and refuses more than 1,024 levels, 1,000,000 elements, 256 nested elements, reference loops, and `<!ENTITY` declarations. It is then drawn on a thread with several times the stack that this depth needs; tests draw the deepest pictures that are accepted. |
| Formulas that overflow the stack | StarMath terms nest at most 96 deep, and a formula whose tree still has more than 512 levels (through repeated scripts, for example) is shown as an error; it is checked and taken apart without recursion. |
| Diagram denial of service | Mermaid source is limited to 64 KiB and 5,000 statements; the layout is iterative with budgets on dummy nodes and crossing counting, so pathological graphs finish quickly (tested with property tests). |
| Macros and scripts | Not implemented, by design. Macros are never loaded or run. |
| Formulas that reach outside (`WEBSERVICE`, `DDE`, `HYPERLINK`, `INDIRECT` to files) | Not implemented. The evaluator is pure: no I/O, no clock except `NOW()`/`TODAY()`, no network. |
| Malicious links (`javascript:`, `file:`, custom schemes) | Only `http`, `https` and `mailto` links are kept on import, accepted when editing, or emitted on export. |
| HTML export injection | All text and attributes are escaped. Exported pages carry `Content-Security-Policy: default-src 'none'` (pictures only as `data:` URLs) and contain no scripts; links get `rel="noopener noreferrer"`. |
| CSV injection into other spreadsheets | CSV export prefixes text starting with `= + - @ Tab CR` with `'` by default. |
| Password-protected (encrypted) documents | Refused with a clear message instead of being half-read. |
| Corrupted saves | Saves go to a temporary file that is `fsync`ed and renamed over the target, so a crash never leaves a truncated document. |
| Saves that expose or misplace a document | The temporary file is always newly created with a random name (never an existing file or link). When a file is replaced, it is private until it is complete and then gets the old file's permissions and group; if the group cannot be kept, it loses access. Access control lists and extended attributes are not copied. Symbolic links are kept and their target is replaced. Read-only files, and anything that is not a regular file, are refused; devices and pipes are not opened as documents either. |
| Lost work | Closing the window, quitting, and Android's back button ask about unsaved changes. Every 30 seconds, and when the app goes to the background, documents with unsaved changes are copied to `recovery` in the settings folder (on Android to `no_backup`, which is left out of cloud backups). On Linux and macOS only the user can read the copies; elsewhere the folder's access rights apply. They are not encrypted. They are deleted when the document is saved or closed. After a crash Akshara offers them, and opens them only if the user agrees, so a file that crashes the app cannot do so at every start. Restored documents never replace the original without asking. |
| Crashes taking down the app | Panics in the core are caught at the FFI boundary and reported as errors; panics in background tasks are reported to whoever waits for them. Stack overflows and running out of memory cannot be caught, so inputs are limited before they can cause them (see above). |
| Privacy | No telemetry, and no network access with two exceptions, which do nothing until the user turns them on: the update check (next row), and the AI chat, which talks HTTP to Ollama on the same computer. `office-ai` accepts only `http://` URLs whose host is `localhost`, `127.x.y.z` or `[::1]`, resolves them without DNS, and has no TLS, proxy or redirect support, so it cannot reach another machine; its replies, including their headers, are limited in size, and the model list in time. The update check is the only Dart code that uses the network. Microphone audio and its text stay on the computer: speech is recognised in-process. On Linux the microphone is reached through the local PulseAudio/PipeWire socket or ALSA. The optional system speech engine uses only the operating system's on-device recognisers (Apple's `requiresOnDeviceRecognition`, Android's `createOnDeviceSpeechRecognizer`, Windows SAPI dictation); cloud recognisers such as WinRT online dictation are never used, and a language without an offline model is reported as unavailable. Android release builds have the `INTERNET` permission for these two exceptions (Android needs it even for connections within the device), and request the microphone (`RECORD_AUDIO`) only when the user dictates with the system engine; macOS builds are sandboxed with the microphone (`device.audio-input`) and outgoing-connection (`network.client`, needed even for loopback inside the sandbox) entitlements, and macOS and iOS ask before using the microphone or speech recognition. |
| Update check | Akshara asks once whether to check for new versions, and does nothing until the user agrees or clicks *Check now*. It then makes at most one automatic request a day (after a failure, one an hour) to `https://api.github.com/repos/revurpk/akshara/releases/latest`, with normal certificate checks, no redirects, and limits on time (15 s) and size (1 MiB). If this build contains a public key, the release must be signed (next row); otherwise only a version number of the exact form `1.2.3` is used, and GitHub is trusted. The request says only that it comes from Akshara: no version, identifier or information about the user, device or documents. GitHub sees the internet address, as every website does. The page that *Get the update* opens is fixed in the app, so the answer cannot send the user elsewhere. Akshara never downloads or installs anything. |
| Takeover of the GitHub account | **Only in builds that contain a public key (`crates/release/release-keys.pub`); it is empty so far, so signatures are not checked yet.** Releases are then signed with an Ed25519 key that is kept by the maintainers, protected by a password, and never on GitHub; a second key is kept apart as a backup. The signature covers the version and the SHA-256 of every package. Akshara contains the public keys (`crates/release`) and only recommends a release that one of them signed, for exactly the version of its tag; the latest signed release that was found stays known if a later answer is not signed. *Check a downloaded file…* compares a download with the signed list. Before signing, `scripts/sign-release.sh` requires proof (GitHub build attestations) that each package was built by the release workflow from the commit that the maintainer's own tag names, and it refuses to work without this check. The release workflow warns if there is no public key, but does not stop. Limits: whoever controls the account can still hide new releases, or mislead people who download without checking; source code that was changed before it was tagged is not noticed; the first installation cannot be checked by Akshara itself; phones cannot check files; and versions without a public key do not check signatures. |
| Android packages | If the maintainers have set up the permanent key (`scripts/create-android-key.sh`), Android only installs an update that is signed with the same key. It has to be a GitHub secret, used only in builds of release tags, so it does not protect against a takeover of the account. |
| Build and dependencies | Release builds use fixed versions of everything: GitHub Actions and Flutter by commit, Rust by version, and the dependencies in `Cargo.lock` and `pubspec.lock` (`--locked`, `--enforce-lockfile`). Every change, every release, and a weekly run check the tests, lints, and the Rust dependencies against the RustSec database; a release is only drafted if they pass. |
| Hostile speech model files | Model files are parsed by a bounds-checked reader: the header must describe a real Whisper model, every count and tensor size is checked against the file length before anything is allocated, and only known tensor types are accepted, so a damaged or crafted file fails with an error. Picking a file only reads its 48-byte header. |
| AI answers | Chat replies are untrusted text. They become documents through the Markdown importer, which builds ordinary paragraphs, tables and Mermaid diagrams (links pass the same `http`/`https`/`mailto` filter; raw HTML stays text); a reply is capped at 16 MiB. |
| Saved AI chats | Chats are saved by default as unencrypted JSON files in the user's settings folder, with the folder's normal access rights; nothing is uploaded by Akshara. *Save chats on this computer* turns this off and deletes the saved copies, and deleting a chat deletes its file (ordinary deletion, not secure erasure) or reports an error. File names are generated, and only files matching that pattern are read or deleted, without following links; files over 64 MiB and damaged files are not read. Android cloud backups exclude the chats (a direct transfer to a new phone does not); other system backups, such as iCloud, Time Machine or a roaming Windows profile, may include them. |
| Programs and libraries planted next to a document | When Akshara is started by opening a document, its current folder is often the folder of that document, which can be full of downloads. Windows looks there for a program that is only given by name, before it looks in `C:\Windows`. Up to 0.3.8 Akshara started `explorer.exe` like this, so a file with that name next to a document could run when Akshara opened a PDF viewer or the update page. Programs are now only started by their full path (`app/lib/core/programs.dart`; a test looks for other calls): the system's own, or one found in an absolute folder of the `PATH`. Akshara's core is only loaded from its own folder, and on Windows the current folder is left out when libraries are looked for (`SetDllDirectoryW`). |
| Privilege | Nothing needs administrator rights: all installers are per-user. |
| Third-party code | The vendored teltools has no dependencies. A panic it had on non-ASCII input (byte-wise string slicing) is fixed and covered by property tests; its upstream test vectors still pass byte for byte. Transliteration runs locally. |

## Limits

All limits are fields of `office_odf::Limits` (`crates/odf/src/limits.rs`):

| Limit | Default |
|---|---|
| Archive size | 256 MiB (96 MiB on phones and 32-bit systems) |
| ZIP entries | 20,000 |
| Uncompressed size per entry / total | 128 MiB / 512 MiB (64 MiB / 192 MiB) |
| Memory for one XML stream (estimated; the document itself comes on top) | 768 MiB (192 MiB) |
| Compression ratio (entries > 8 MiB) | 500 : 1 |
| XML depth / nodes / attributes per element | 256 / 4,000,000 / 1,024 |
| Spreadsheet cells loaded | 4,000,000 |
| Text blocks (paragraphs, table rows) | 2,000,000 |

## Verification

- Property-based tests (`proptest`) feed random bytes and random grammar
  fragments to every loader and parser and assert that nothing panics and
  that output is always well formed: `crates/*/tests`.
- Explicit hostile-input tests cover billion laughs, deep nesting, ZIP
  bombs, huge repeat counts, unsafe names, encrypted packages,
  `javascript:` links and CSV injection.
- Tests for stack use run on a 1 MiB stack, like the app's background
  threads, and were checked to crash without the limits.
- `cargo clippy` is clean and `unwrap()` is linted in library code.

## Reporting a vulnerability

Please report security issues privately to the maintainers rather than in a
public issue, with a sample file if possible.
