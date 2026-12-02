# Building Akshara Office

Everything below installs into your user account; no step needs administrator
rights, except where an operating system's own developer tools (Xcode,
Visual Studio) must be installed once.

## Prerequisites (all platforms)

1. **Rust** (stable, 1.92 or newer): `curl -sSf https://sh.rustup.rs | sh`
   (Windows: `rustup-init.exe`). It installs into `~/.cargo`.
2. **Flutter SDK** 3.50 or newer: download and unpack from
   <https://docs.flutter.dev/get-started/install>, and add `flutter/bin` to `PATH`.
3. Check with `cargo --version` and `flutter doctor`.

The app has no third-party Dart packages, only the Flutter SDK and the
first-party `material_ui` and `cupertino_ui` packages, so after the first `flutter pub get` it
builds offline (`flutter pub get --offline`).

## Rust core and tests

```bash
cargo build --release -p akshara-ffi      # target/release/libakshara.{so,dylib,dll}
cargo build --release -p office-pdf       # target/release/akshara-pdf, which reads PDF files (desktops)
cargo test --workspace                    # all Rust tests
cargo clippy --workspace --all-targets    # lints
cargo doc --no-deps --open                # API documentation
cargo run -p icongen --release            # regenerate all icons from branding/*.svg
```

## Linux desktop

Needs `clang`, `cmake`, `ninja`, `pkg-config` and the GTK 3 development
files, and the ALSA development files for microphone capture (Debian/Ubuntu:
`clang cmake ninja-build pkg-config libgtk-3-dev libasound2-dev`; Fedora:
`alsa-lib-devel`). The installed app needs `libasound.so.2`, which every
desktop distribution ships.
Without root, you can unpack the same packages into a private sysroot and put
small wrapper scripts on `PATH`; this repository was developed that way (see
`scripts/local-env.sh` if present).

```bash
./run.sh                               # build and start
packaging/linux/build-package.sh       # dist/akshara-<ver>-linux-x64.tar.gz
```

`app/linux/CMakeLists.txt` builds the Rust core with Cargo automatically and
bundles `libakshara.so` and `akshara-pdf` into `bundle/lib/`. Set
`AKSHARA_PREBUILT_LIB` to use a prebuilt library instead, with `akshara-pdf`
in the same folder.

## Windows desktop

Needs Visual Studio 2022 (or the Build Tools) with the "Desktop development
with C++" workload, Rust with the MSVC toolchain, Git, Flutter, and
[Inno Setup 6](https://jrsoftware.org/isinfo.php) for the installer.

The easiest way to get a Windows installer is the PowerShell script. It
checks every dependency, fetches what is missing, and then builds:

```powershell
powershell -ExecutionPolicy Bypass -File packaging\windows\build-installer.ps1
```

| Dependency | If missing |
|---|---|
| Visual Studio 2022 C++ tools + CMake | stops with instructions; `-InstallVsBuildTools` installs them (UAC prompt) |
| Rust (MSVC, 1.92+) | installs rustup per user (`~\.cargo`) |
| Git | unpacks MinGit into the tools folder |
| Flutter (Dart 3.14+) | unpacks the current stable SDK into the tools folder (the release workflow installs a fixed version first) |
| Inno Setup 6 | installs it per user into the tools folder |

Fetched tools go to `%LOCALAPPDATA%\Akshara\build-tools` (change with
`-ToolsDir`) and are reused next time. Apart from the Visual Studio Build
Tools, nothing needs administrator rights. Every download is over HTTPS and
is verified before use: rustup and Flutter by their published SHA-256 sums,
MinGit and Inno Setup (from their official GitHub releases) by GitHub's
SHA-256 asset digests, and the installers also by their Authenticode
signatures. If GitHub's anonymous API limit (60 requests an hour) is hit,
set `GITHUB_TOKEN`.

| Option | Effect |
|---|---|
| `-CheckOnly` | report which dependencies are present, build nothing |
| `-Offline` | never download; stop if something is missing |
| `-InstallVsBuildTools` | install the Visual Studio C++ Build Tools if missing |
| `-Test` | run the Rust and Flutter tests before packaging |
| `-NoPortable` | skip the portable zip |
| `-ToolsDir <path>` | where fetched tools go |

It writes `dist\akshara-<ver>-windows-x64-setup.exe` and
`dist\akshara-<ver>-windows-x64-portable.zip`, and prints their SHA-256 sums.

With the tools already installed, Git Bash works too:

```bash
./run.sh                                    # build and start
packaging/windows/build-installer.sh        # per-user setup .exe + portable zip
```

CMake builds the Rust core and installs `akshara.dll` and `akshara-pdf.exe` next to the
executable.

## macOS

Needs Xcode (with command-line tools), Rust and Flutter.

```bash
scripts/build-native.sh macos   # universal static library (arm64 + x86_64)
./run.sh                        # build and start
packaging/macos/build-dmg.sh    # dist/akshara-<ver>-macos.dmg
```

### Cross-compiling the core from Linux (or Windows)

The Rust core is linked into the app as a **static** library, and building a
static library needs no Apple linker or SDK. So the macOS core can be built
on Linux with just rustup (the targets are downloaded once):

```bash
scripts/build-native.sh macos
# -> target/universal-apple-darwin/release/libakshara.a (arm64 + x86_64)
```

The script builds `aarch64-apple-darwin` and `x86_64-apple-darwin` static
libraries with `cargo rustc --crate-type staticlib` and merges them with
`lipo` where it exists, otherwise with `tools/fatlib`, a small Rust tool that
writes the same universal ("fat") file format. `scripts/build-native.sh ios`
works the same way for the device and simulator libraries.

Flutter's macOS build (Dart AOT compilation for macOS, the Swift runner,
code signing) and `hdiutil` only exist on macOS, so the app bundle and the
disk image are made there, from the prebuilt core:

```bash
# on the Mac, with target/universal-apple-darwin/release/libakshara.a copied over
packaging/macos/build-dmg.sh --prebuilt-core
```

This also needs Rust on the Mac, for `akshara-pdf` (next section).

The release workflow (below) automates this: an Ubuntu job cross-compiles
the core, and a macOS job builds `akshara-pdf`, `Akshara.app` and the `.dmg`.

### The program that reads PDF files

`akshara-pdf` is a program, not a library, so it needs Apple's linker and can
only be built on a Mac: `scripts/build-native.sh macos-pdf` builds it for both
kinds of Macs. Xcode does not know about it. After each build,
`packaging/macos/add-pdf-reader.sh` copies it into `Contents/MacOS`, where the app
looks for it, and signs the app again with the same entitlements, because
a signed app must not change. `run.sh` and `build-dmg.sh` do this themselves. If
you build with `flutter build macos` or Xcode, run it yourself, or the app
cannot read PDF files.

`build-dmg.sh` then checks the finished app and makes no disk image if
something is wrong: the signatures, and that `akshara-pdf` contains both
kinds of code and works (`scripts/check-pdf-reader.sh`), as far as the Mac can
run them. Apple chips need Rosetta to check the Intel code; otherwise there is
a warning. It also says whether the app is sandboxed. The release
workflow runs the tests of `akshara-pdf` on a Mac too, with its memory limit.

On GitHub's Mac with an Apple chip, the release workflow built `akshara-pdf`
for both kinds of Macs, its tests passed, and in the finished app it worked
for both (the Intel code with Rosetta). **The app itself has not been used on a
Mac yet.** Try it with the app from the disk image (the release workflow can be
run by hand without a tag; it then only makes packages to download, no
release):

1. Install it with *Install for me*, and once by dragging it. Open it
   with right-click → *Open*. If macOS blocks `akshara-pdf` (because it was
   downloaded and is only signed ad hoc), reading a PDF fails.
2. In the AI chat, extract the text of a PDF file with text and of a scan, and
   summarise a long one. Try **Stop**, and a file that is not a PDF.
3. Look for `akshara-pdf` in Activity Monitor: it must not stay after **Stop** or
   after Akshara is closed.
4. Do this on a Mac with an Apple chip and on one with an Intel chip, or with
   Rosetta.

The Rust core is linked statically through `macos/Flutter/Flutter-*.xcconfig`
(`-force_load` plus `-u` for the three entry points). For public
distribution, sign with a Developer ID and notarize; the script applies an
ad-hoc signature only.

### macOS sandbox

**The app in the disk image is not sandboxed.** Xcode signs the release build
with `macos/Runner/Release.entitlements`, which turn the sandbox on. But
`build-dmg.sh` then signs the app again with
`codesign --force --deep --sign -`, without `--entitlements` or
`--preserve-metadata=entitlements`, so the entitlements are left out. The
release workflow of 0.3.10 confirmed it: `build-dmg.sh` says at its end whether
the app is sandboxed. Earlier versions were made the same way. The microphone
should work without the entitlement, which macOS only asks for in a sandbox or
with the hardened runtime (not tested); it still asks before the app uses it. For any app, look for
`com.apple.security.app-sandbox` in the output of:

```bash
codesign -d --entitlements - --xml /path/to/Akshara.app
```

Do not just add the entitlements to that command. They do not let the app
open files that the user chooses, and Akshara has its own file browser
instead of the system's file panel, so the sandbox would limit it to its own
folders. First the app has to use the system's file panel, with the
`com.apple.security.files.user-selected.read-write` entitlement, and keep its
access to recent files. Then sign the parts of the app from the inside out
instead of with `--deep`, and test files, saving, printing, the microphone
and Ollama on a Mac. Also test `akshara-pdf`: macOS should apply the
app's sandbox to it, and it needs no access to files. If it is signed with
entitlements of its own, they must be exactly
`com.apple.security.app-sandbox` and `com.apple.security.inherit`.

## Android

Needs the Android SDK and NDK (Android Studio, or the command-line tools),
Rust targets and `cargo-ndk`:

```bash
cargo install cargo-ndk
export ANDROID_NDK_HOME=/path/to/ndk
packaging/android/build-apk.sh      # dist/app-<abi>-release.apk
```

Gradle can also build the core itself: the `buildRustCore` task in
`app/android/app/build.gradle.kts` runs `cargo ndk` before every build (pass
`-PskipRustCore` to use libraries you built separately).

## iOS

Needs Xcode, Rust and Flutter, and an Apple developer team for signing.

```bash
scripts/build-native.sh ios     # static libraries for device and simulator
packaging/ios/build-ipa.sh
```

The static library is linked through `ios/Flutter/{Debug,Release}.xcconfig`.

## Flutter tests

```bash
cargo build -p akshara-ffi -p office-pdf
cd app && flutter test       # finds ../target/debug/libakshara.* automatically
flutter analyze
```

Set `AKSHARA_LIB=/path/to/libakshara.so` to test against another build.

## Debug screenshots

Debug builds can render the Home screen and every open tab to PNG files and
then exit, which is useful for documentation and visual checks:

```bash
AKSHARA_SCREENSHOT_DIR=/tmp/shots app/build/linux/x64/debug/bundle/akshara doc.odt
```

This hook is compiled out of release builds.

## Verified in this repository

The macOS universal and iOS static core libraries were cross-compiled on
Linux and checked (`file` reports a Mach-O universal binary with x86_64 and
arm64 slices exporting the three entry points); they have not been linked
into an app here.


The Rust workspace (tests, clippy, rustdoc), the Flutter analyzer and tests,
and the **Linux** desktop release build and per-user installer were built and
exercised on Linux x86-64. The Windows, macOS, Android and iOS projects,
build scripts and installer definitions are complete, but they need those
platforms' toolchains to build and have not been compiled here.

## Voice input during development

The speech engine (`crates/voice`) is compiled with optimisations even in
debug builds (see `[profile.dev.package.*]` in `Cargo.toml`); unoptimised
it is too slow to use. To try it without the app:

```bash
cargo run --release -p office-voice --example transcribe -- ggml-base.bin speech.wav te
```

Model files come from <https://huggingface.co/ggerganov/whisper.cpp>.
The protocol tests include a real transcription when
`AKSHARA_WHISPER_MODEL` and `AKSHARA_WHISPER_WAV` point at a model and a WAV
file (for example `ggml-tiny.bin` and whisper.cpp's `samples/jfk.wav`).

## Release builds on GitHub Actions

`.github/workflows/release.yml` ("Release builds") builds every package. Run
it from the Actions tab, or push a version tag (`git tag v0.3.0 && git push
origin v0.3.0`). Each job uploads its files as a workflow artifact; a tag
also gathers them, with `SHA256SUMS.txt`, into a **draft** GitHub release
that you review and publish by hand.

| Job | Runner | Script | Output |
|---|---|---|---|
| Apple Rust cores | Ubuntu | `scripts/build-native.sh macos` and `ios` | static libraries for the two jobs below |
| macOS | macOS | `packaging/macos/build-dmg.sh --prebuilt-core` | `akshara-<ver>-macos.dmg` (ad-hoc signed) |
| iOS | macOS | `packaging/ios/build-ipa.sh --unsigned --prebuilt-core` | `akshara-<ver>-ios-unsigned.ipa` |
| Linux | Ubuntu | `packaging/linux/build-package.sh` | `akshara-<ver>-linux-x64.tar.gz` |
| Windows | Windows | `packaging/windows/build-installer.ps1` | `-setup.exe` and `-portable.zip` |
| Android | Ubuntu | `packaging/android/build-apk.sh` | `akshara-<ver>-android-<abi>.apk` |

Things the workflow cannot do without your keys:

- **iOS** apps only install when signed by Apple. The workflow builds an
  unsigned IPA (proof that it builds, and a starting point for re-signing);
  signed builds need an Apple Developer certificate and provisioning profile
  stored as repository secrets.
- **Android** release APKs are signed with the build machine's debug key,
  which differs on every CI run, until you add a permanent key (below). A
  newer APK then installs over an older one that has the same key.
- **macOS** builds are signed ad hoc, not with a Developer ID, and are not
  notarized, so users open them once with right-click → *Open*.
- The **Linux** package is built on the newest Ubuntu runner and needs a
  glibc at least as new as that image's.

## Signing releases

Signing is optional. Until a public key is in
`crates/release/release-keys.pub`, releases need no signature, the workflow
shows a warning, and Akshara recommends new releases by their version number.

Once it contains a key, Akshara only recommends releases signed with a key
that is **not** on GitHub, so that taking over the GitHub account is not
enough to spread a harmful version. **From then on every release must be
signed**, or versions with the key will tell users not to install it.

Once, in a terminal of your own (the scripts ask for passwords):

1. `cargo install rsign2 --locked`, and install a current
   [GitHub CLI](https://github.com/cli/cli/releases) (`gh attestation verify
   --help` must list `--source-digest`).
2. `scripts/create-release-key.sh release`, then
   `scripts/create-release-key.sh backup`. Keep copies of both secret keys
   somewhere safe, the backup key not on this computer.
3. Commit `crates/release/release-keys.pub`.
4. Optional, for Android updates without uninstalling:
   `scripts/create-android-key.sh`, then the two commands it prints.
   Users have to uninstall an older version one last time.

For every release after that:

1. Tag the commit and push the tag. The workflow builds the packages,
   records which commit they come from, and makes a draft release. Edit its
   notes now.
2. `scripts/sign-release.sh 0.3.7` checks the packages, shows what it will
   sign, asks for the password, and adds the signed part to the notes.
3. Publish the draft. If you edit the notes later, leave the signed part
   alone; otherwise Akshara no longer recommends the release.

If the release key is lost or may be known to somebody else, remove its line
from `release-keys.pub`, create a new one, and sign the next release with the
backup key (`AKSHARA_KEY_NAME=backup scripts/sign-release.sh …`), which
installed versions already trust. They keep trusting the old key until they
are updated. If both keys are lost, users have to be told to update by hand.
Any package on disk can be checked with release notes saved as a file:

```bash
cargo run --locked -p office-release --example check -- notes.md akshara-0.3.7-linux-x64.tar.gz
```
