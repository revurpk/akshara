#!/usr/bin/env bash
# Signs a draft release on your own computer (see docs/building.md):
#
#   scripts/sign-release.sh 0.3.7
#
# 1. Downloads the packages of the draft release.
# 2. Checks that GitHub's release workflow built each of them from exactly
#    the commit that the tag names in *this* repository. This is why the tag
#    must be one you made or checked.
# 3. Shows them, asks, and signs the list of their SHA-256 checksums with
#    your secret key (it asks for the password).
# 4. Checks the result like Akshara does and adds it to the release notes.
#
# It does not publish the release. If you edit the notes later, leave the
# signed part as it is.
#
# Needs gh (with "gh attestation verify --source-digest"), cargo, and rsign
# (cargo install rsign2 --locked) or minisign. AKSHARA_KEY_DIR is the folder
# of the secret key (~/.config/akshara-release), AKSHARA_KEY_NAME its name
# ("release", or "backup").
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ -f scripts/local-env.sh ]] && source scripts/local-env.sh

fail() { echo "error: $*" >&2; exit 1; }

version="${1:-}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: $0 VERSION (such as 0.3.7)"
tag="v$version"
repo="revurpk/akshara"
workflow="$repo/.github/workflows/release.yml"
secret="${AKSHARA_KEY_DIR:-$HOME/.config/akshara-release}/${AKSHARA_KEY_NAME:-release}.key"

for tool in git gh cargo sha256sum; do
    command -v "$tool" >/dev/null || fail "'$tool' is not installed"
done
help="$(gh attestation verify --help 2>&1 || true)"
for option in --source-digest --source-ref --signer-workflow --deny-self-hosted-runners; do
    # Without these checks you would sign files without knowing where they come from.
    grep -q -- "$option" <<< "$help" || fail "this gh cannot check where files were built ($option). Install a current version, for example from https://github.com/cli/cli/releases"
done
command -v rsign >/dev/null || command -v minisign >/dev/null || fail "rsign is not installed. Install it: cargo install rsign2 --locked"
[[ -f "$secret" ]] || fail "there is no secret key $secret (see scripts/create-release-key.sh)"
[[ -z "$(git status --porcelain -- crates/release)" ]] || fail "crates/release has uncommitted changes"

commit="$(git rev-parse --verify --quiet "refs/tags/$tag^{commit}")" || fail "there is no tag $tag in this repository"
git diff --quiet "$commit" HEAD -- crates/release/release-keys.pub || fail "the public keys in $tag differ from the current ones; check out $tag to sign it"
[[ "$(gh release view "$tag" --repo "$repo" --json isDraft --jq .isDraft)" == "true" ]] || fail "$tag is not a draft release"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/files"
echo "Downloading the packages of $tag..."
gh release download "$tag" --repo "$repo" --dir "$work/files" --pattern "akshara-$version-*"

shopt -s nullglob
files=("$work/files"/*)
(( ${#files[@]} > 0 )) || fail "the release has no packages"
echo "Checking that they were built from $commit..."
for file in "${files[@]}"; do
    gh attestation verify "$file" --repo "$repo" --signer-workflow "$workflow" \
        --source-digest "$commit" --source-ref "refs/tags/$tag" --deny-self-hosted-runners >/dev/null \
        || fail "$(basename "$file") was not built by the release workflow from this commit. Do not publish this release."
    echo "  ok: $(basename "$file")"
done

manifest="$work/manifest"
echo "Akshara release $version" > "$manifest"
(cd "$work/files" && LC_ALL=C sha256sum -- *) >> "$manifest"

echo
echo "Commit: $(git log -1 --format='%h %s (%an, %ad)' --date=short "$commit")"
cat "$manifest"
echo
read -r -p "Sign this release? Type the version ($version) to confirm: " answer
[[ "$answer" == "$version" ]] || fail "not signed"

comment="Akshara $version, commit $commit"
if command -v rsign >/dev/null; then
    rsign sign -s "$secret" -x "$work/signature" -t "$comment" "$manifest"
else
    minisign -S -s "$secret" -x "$work/signature" -t "$comment" -m "$manifest"
fi

begin="-----BEGIN AKSHARA RELEASE-----"
end="-----END AKSHARA RELEASE-----"
gh release view "$tag" --repo "$repo" --json body --jq .body | tr -d '\r' > "$work/old"
# Replaces the signed section of an earlier run (it is the last one).
sed '/^## Signature$/,$d' "$work/old" > "$work/notes"
if grep -qF -e "$begin" -e "$end" "$work/notes"; then
    fail "the release notes contain another signed part; remove it first"
fi
{
    printf '\n## Signature\n\n'
    printf 'Akshara checks this by itself (About → Check a downloaded file…).\n\n```\n%s\n' "$begin"
    cat "$manifest"
    echo "-----AKSHARA RELEASE SIGNATURE-----"
    # Exactly one line end after the last line.
    printf '%s\n' "$(cat "$work/signature")"
    printf '%s\n```\n' "$end"
} >> "$work/notes"

cargo run --quiet --locked -p office-release --example check -- "$work/notes" "${files[@]}"
gh release edit "$tag" --repo "$repo" --draft --notes-file "$work/notes" >/dev/null
echo
echo "The draft $tag is signed. Check it on GitHub, then publish it:"
echo "  gh release edit $tag --repo $repo --draft=false --latest"
