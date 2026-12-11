# Akshara Office: project notes

- Rust workspace (crates/odf, writer, calc, draw, math, indic, voice, ai,
  pdf, release, ffi; tools/icongen, tools/fatlib) and a Flutter app in app/. crates/draw
  holds Impress/Draw shapes, pictures, the Mermaid engine and ODP/ODG I/O;
  crates/voice is offline Whisper speech-to-text (whisper.cpp ggml model
  files, cpal microphone capture); crates/ai is the Ollama client.
- This is not a Python project: run.sh checks for cargo and flutter instead
  of uv (deliberate exception to the global rule).
- The macOS/iOS Rust core cross-compiles on Linux:
  `scripts/build-native.sh macos` (static libs + tools/fatlib); the app
  bundle and .dmg need a Mac. The "Release builds" GitHub workflow
  (.github/workflows/release.yml, on v* tags or by hand) builds Linux,
  Windows, macOS, Android and unsigned iOS packages.
- License: Apache-2.0 (Cargo `license.workspace`), fonts are SIL OFL.
- Check everything with:
  `cargo test --workspace && cargo clippy --workspace --all-targets`
  `cargo build -p akshara-ffi -p office-pdf && (cd app && flutter analyze && flutter test)`
- Core crates forbid `unsafe`; only crates/ffi/src/lib.rs may use it.
- third_party/teltools is vendored upstream code (excluded from the
  workspace): keep changes minimal, list them in PATCHES.md, and run
  `(cd third_party/teltools && cargo test)` to check upstream vectors.
- UI strings go through `t('English text')`; add every new key to all
  tables in app/lib/l10n (test/l10n_test.dart enforces this).
  Exception: the AI memory explanation (app/lib/assist/memory_help.dart)
  stays in English for every user, at the maintainer's request, because
  it is what users agree to and the translations have had little testing.
- The app must not use the network or need admin rights; do not add
  plugins/packages that do. Only two exceptions, both opt-in: the AI chat
  talks to Ollama over HTTP on loopback only (office-ai refuses any other
  host), and the update check (app/lib/core/update_check.dart) reads the
  latest release from one fixed GitHub address over HTTPS, sends nothing
  about the user, and never downloads or installs anything. Release signing
  is optional: only once crates/release/release-keys.pub contains a key are
  releases trusted only if one of its keys signed them.
- Never create, ask for, or handle the secret release keys or their
  passwords; the maintainer runs scripts/create-release-key.sh,
  scripts/create-android-key.sh and scripts/sign-release.sh (docs/building.md).
- SVG must only reach usvg/resvg through crates/draw/src/svg.rs, which
  bounds depth and size first: a stack overflow or running out of memory
  cannot be caught. Never hold the document registry lock (crates/ffi)
  while waiting for files or the network: read files before `registry()`
  and write them after the guard is dropped. Debug builds check this at
  every file access in crates/ffi/src/api.rs (`assert_unlocked`); use
  its `read_file_limited` / `write_*` wrappers, not office_odf's.
- Start programs only through app/lib/core/programs.dart, by full path, and
  load libraries only by full path (Windows system DLLs through
  `windowsSystemLibrary`; other system libraries excepted): a name alone
  can be a file in the current folder, next to a downloaded document.
- PDF files are only read by the program akshara-pdf (crates/pdf), which has
  a memory limit, for the same reason; never link office-pdf into the app.
  It comes with the desktop packages; phones refuse PDF files. On macOS
  packaging/macos/add-pdf-reader.sh must add it before the last signing.
- Linux builds need the ALSA development files (`libasound2-dev`) for
  microphone capture. Real-model voice test: set AKSHARA_WHISPER_MODEL and
  AKSHARA_WHISPER_WAV (e.g. whisper.cpp's ggml-tiny.bin and jfk.wav).
- Every new commit bumps the version: run `scripts/bump-version.sh`
  (patch by default; `minor` / `major` when asked) before committing and
  include its changes in the commit. It updates Cargo.toml, Cargo.lock,
  app/pubspec.yaml (+1 build number), the Inno Setup default and
  docs/installing.md. Amending a commit does not bump again.
