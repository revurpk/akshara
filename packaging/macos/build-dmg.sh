#!/usr/bin/env bash
# Builds Akshara.app and a disk image. Run on macOS with Xcode, Rust and
# Flutter. Users install by dragging the app to the "Applications" folder in
# their home directory (~/Applications), which needs no administrator rights,
# or by double-clicking "Install for me.command" inside the image.
#
#   packaging/macos/build-dmg.sh                  # builds the Rust core too
#   packaging/macos/build-dmg.sh --prebuilt-core  # uses a core cross-compiled
#                                                 # elsewhere (Linux: scripts/
#                                                 # build-native.sh macos)
#
# With --prebuilt-core, put the universal library at
# target/universal-apple-darwin/release/libakshara.a first. akshara-pdf, the
# program that reads PDF files, can only be built on a Mac. So Rust is still needed
# there, unless akshara-pdf (universal, too) is in the same folder.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
version="$(grep -m1 '^version' Cargo.toml | sed -E 's/.*"(.*)".*/\1/')"
core="target/universal-apple-darwin/release/libakshara.a"
reader="target/universal-apple-darwin/release/akshara-pdf"
if [[ "${1:-}" == "--prebuilt-core" ]]; then
    [[ -f "$core" ]] || { echo "error: $core is missing (build it with scripts/build-native.sh macos)" >&2; exit 1; }
    lipo -info "$core"
    [[ -f "$reader" ]] || scripts/build-native.sh macos-pdf
else
    scripts/build-native.sh macos
    scripts/build-native.sh macos-pdf
fi
# Also of a prebuilt one.
lipo "$reader" -verify_arch arm64 x86_64
(cd app && { flutter pub get --enforce-lockfile --offline >/dev/null || flutter pub get --enforce-lockfile; } && flutter build macos --release)
stage="dist/dmg"
rm -rf "$stage" && mkdir -p "$stage"
cp -R app/build/macos/Build/Products/Release/Akshara.app "$stage/"
cp packaging/macos/install-for-me.command "$stage/Install for me.command"
chmod +x "$stage/Install for me.command"
cp LICENSE NOTICE "$stage/"
app="$stage/Akshara.app"
packaging/macos/add-pdf-reader.sh "$app" "$reader"
# Ad-hoc signature so Gatekeeper can verify integrity; replace with a
# Developer ID signature and notarization for public distribution.
codesign --force --deep --sign - "$app"

# Check the app as it will be shipped, also what cannot be seen without a Mac.
codesign --verify --deep --strict --verbose=2 "$app"
inside="$app/Contents/MacOS/akshara-pdf"
lipo "$inside" -verify_arch arm64 x86_64
checked=0
for arch in arm64 x86_64; do
    # Macs with Apple chips run Intel programs only with Rosetta, and Intel
    # Macs never run programs for Apple chips.
    if arch "-$arch" /usr/bin/true 2>/dev/null; then
        scripts/check-pdf-reader.sh arch "-$arch" "$inside"
        checked=$((checked + 1))
    else
        echo "warning: akshara-pdf for $arch cannot run on this Mac and was not checked" >&2
    fi
done
[[ $checked -gt 0 ]] || { echo "error: akshara-pdf was not checked" >&2; exit 1; }
if ! entitlements="$(codesign -d --entitlements - --xml "$app" 2>/dev/null)"; then
    echo "warning: it is not known whether the app in the disk image is sandboxed (codesign failed)" >&2
elif [[ "$entitlements" == *com.apple.security.app-sandbox* ]]; then
    echo "The app in the disk image IS sandboxed (see docs/building.md)."
else
    echo "The app in the disk image is NOT sandboxed (see docs/building.md)."
fi
hdiutil create -volname "Akshara Office" -srcfolder "$stage" -ov -format UDZO "dist/akshara-$version-macos.dmg"
echo "Created dist/akshara-$version-macos.dmg"
