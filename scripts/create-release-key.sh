#!/usr/bin/env bash
# Creates a key for signing releases and adds its public part to
# crates/release/release-keys.pub, which is built into Akshara:
#
#   scripts/create-release-key.sh release   # the key you normally use
#   scripts/create-release-key.sh backup    # a spare, kept somewhere else
#
# Run it yourself in a terminal: it asks for a password. The secret key stays
# in ~/.config/akshara-release (AKSHARA_KEY_DIR changes that). Never put it
# or its password on GitHub, in the repository, or in a chat.
#
# Needs rsign (cargo install rsign2 --locked) or minisign.
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
[[ -f scripts/local-env.sh ]] && source scripts/local-env.sh

name="${1:-}"
if [[ "$name" != "release" && "$name" != "backup" ]]; then
    echo "usage: $0 release|backup" >&2
    exit 2
fi
dir="${AKSHARA_KEY_DIR:-$HOME/.config/akshara-release}"
keys="crates/release/release-keys.pub"
secret="$dir/$name.key"
public="$dir/$name.pub"
if [[ -e "$secret" || -e "$public" ]]; then
    echo "error: $secret or $public already exists; it is not replaced" >&2
    exit 1
fi
mkdir -p "$dir"

if command -v rsign >/dev/null; then
    rsign generate -p "$public" -s "$secret" -c "Akshara $name key"
elif command -v minisign >/dev/null; then
    minisign -G -p "$public" -s "$secret" -c "Akshara $name key"
else
    echo "error: rsign is not installed. Install it: cargo install rsign2 --locked" >&2
    exit 1
fi

line="$(grep -E '^RW[A-Za-z0-9+/=]+$' "$public")"
printf '# %s key, created %s\n%s\n' "$name" "$(date +%F)" "$line" >> "$keys"
cargo run --quiet --locked -p office-release --example check -- --keys

cat <<DONE

Created the $name key.
  secret key: $secret  (protected by your password)
  public key: added to $keys; commit that file

Copy the secret key to a second place that you control, such as a USB stick
in a drawer, and keep the password in a password manager.
DONE
if [[ "$name" == "backup" ]]; then
    echo "Then delete $secret from this computer: the backup key should"
    echo "survive if this computer is lost, stolen or broken into."
else
    echo "Now create the backup key: $0 backup"
fi
