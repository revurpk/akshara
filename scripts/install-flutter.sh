#!/usr/bin/env bash
# Installs the Flutter version that Akshara is built with into DIR (used by
# the GitHub workflows):
#
#   scripts/install-flutter.sh DIR
#
# A tag can be moved, so the commit is checked as well. To update, change
# both values together:
#   git ls-remote --tags https://github.com/flutter/flutter.git VERSION
set -euo pipefail

version="3.50.0"
commit="ab2912035e160d9cad6306df307576da6128ebdb"

dir="${1:?usage: $0 DIR}"
git clone --quiet --depth 1 --branch "$version" https://github.com/flutter/flutter.git "$dir"
actual="$(git -C "$dir" rev-parse HEAD)"
if [[ "$actual" != "$commit" ]]; then
    echo "error: Flutter $version is commit $actual, expected $commit" >&2
    rm -rf "$dir"
    exit 1
fi
echo "Flutter $version ($commit) is in $dir"
