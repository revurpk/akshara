#!/usr/bin/env bash
# Checks that akshara-pdf works: that it reads text, draws a page and refuses
# a file that is not a PDF. The arguments are the command to run it:
#
#   scripts/check-pdf-reader.sh target/release/akshara-pdf
#   scripts/check-pdf-reader.sh arch -x86_64 path/to/akshara-pdf
set -euo pipefail
[[ $# -gt 0 ]] || { echo "usage: $0 COMMAND..." >&2; exit 2; }

fail() {
    local message="$1"
    shift
    echo "error: akshara-pdf does not work: $message ($*)" >&2
    exit 1
}

# A page with the text "Hello". There is no cross-reference table, so this
# also checks that the reader repairs files.
pdf() {
    cat << 'END'
%PDF-1.4
1 0 obj <</Type/Catalog/Pages 2 0 R>> endobj
2 0 obj <</Type/Pages/Kids[3 0 R]/Count 1/MediaBox[0 0 200 100]>> endobj
3 0 obj <</Type/Page/Parent 2 0 R/Contents 4 0 R/Resources<</Font<</F1 5 0 R>>>>>> endobj
4 0 obj <</Length 35>> stream
BT /F1 12 Tf 20 50 Td (Hello) Tj ET
endstream endobj
5 0 obj <</Type/Font/Subtype/Type1/BaseFont/Helvetica>> endobj
trailer <</Root 1 0 R>>
END
}

text="$(pdf | "$@" text 1 1)" || fail "it cannot read text" "$@"
[[ "$text" == "+Hello" ]] || fail "it reads '$text' instead of '+Hello'" "$@"

# The first bytes of a PNG picture, without the 0x89.
png="$(pdf | "$@" page 1 200 | LC_ALL=C tr -cd 'A-Z' | cut -c1-3 | sed -n 1p)" || fail "it cannot draw a page" "$@"
[[ "$png" == "PNG" ]] || fail "it does not draw a PNG picture" "$@"

code=0
echo "hello" | "$@" count > /dev/null 2>&1 || code=$?
[[ $code -eq 2 ]] || fail "it ends with code $code instead of 2 for a file that is not a PDF" "$@"

echo "akshara-pdf works: $*"
