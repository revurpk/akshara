#!/usr/bin/env bash
# Adds akshara-pdf, the program that reads PDF files, to a built macOS app:
#
#   packaging/macos/add-pdf-reader.sh path/to/Akshara.app path/to/akshara-pdf
#
# The app starts it from Contents/MacOS, next to its own program. A signed app
# must not change, so the app is signed again (ad hoc). It keeps its
# entitlements. akshara-pdf has none: if the app is sandboxed, macOS applies the
# same sandbox to the programs it starts. It gets files from its standard
# input, so it needs no access to them.
set -euo pipefail
[[ $# -eq 2 ]] || { echo "usage: $0 APP AKSHARA-PDF" >&2; exit 2; }
app="$1"
reader="$2"
[[ "$(uname -s)" == Darwin ]] || { echo "error: this needs a Mac (codesign)" >&2; exit 1; }
[[ -x "$app/Contents/MacOS/Akshara" ]] || { echo "error: $app is not Akshara.app" >&2; exit 1; }
[[ -f "$reader" ]] || { echo "error: $reader is missing (build it with scripts/build-native.sh macos-pdf)" >&2; exit 1; }

inside="$app/Contents/MacOS/akshara-pdf"
# A new file: macOS remembers the signature of a program that has run, and can
# refuse to run it if its content is replaced.
rm -f "$inside"
cp "$reader" "$inside"
chmod 755 "$inside"
# From the inside out: the signature of the app covers the one of akshara-pdf.
codesign --force --sign - --identifier org.akshara.office.pdf "$inside"
codesign --force --sign - --preserve-metadata=entitlements "$app"
