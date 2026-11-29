#!/usr/bin/env bash
# Creates the permanent key for signing the Android packages, so that a new
# version can be installed over an old one:
#
#   scripts/create-android-key.sh
#
# Run it yourself in a terminal: it asks for a password twice. It then prints
# how to give the key to the release workflow as GitHub secrets. Unlike the
# release key (create-release-key.sh) it has to be on GitHub, because the
# packages are built there; it makes updates possible, but does not prove
# who made a package.
#
# Keep the file and the password for good: if they are lost, users have to
# uninstall Akshara once more. Needs openssl.
set -euo pipefail
umask 077

dir="${AKSHARA_KEY_DIR:-$HOME/.config/akshara-release}"
store="$dir/android.p12"
[[ ! -e "$store" ]] || { echo "error: $store already exists; it is not replaced" >&2; exit 1; }
command -v openssl >/dev/null || { echo "error: openssl is not installed" >&2; exit 1; }
mkdir -p "$dir"

read -r -s -p "Password for the new key (at least 12 characters): " password; echo
read -r -s -p "The same password again: " again; echo
[[ "$password" == "$again" ]] || { echo "error: the passwords differ" >&2; exit 1; }
(( ${#password} >= 12 )) || { echo "error: the password is too short" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# The password is passed in the environment, which other users cannot read.
export AKSHARA_P12_PASSWORD="$password"
openssl req -x509 -newkey rsa:4096 -sha256 -days 18250 -subj "/CN=Akshara Office" \
    -passout env:AKSHARA_P12_PASSWORD -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
openssl pkcs12 -export -name akshara -inkey "$work/key.pem" -in "$work/cert.pem" \
    -passin env:AKSHARA_P12_PASSWORD -passout env:AKSHARA_P12_PASSWORD -out "$store"

cat <<DONE

Created $store. Copy it to a second place that you control, and keep the
password in a password manager. To use it for release builds, run:

  base64 -w0 "$store" | gh secret set AKSHARA_ANDROID_KEYSTORE --repo revurpk/akshara
  gh secret set AKSHARA_ANDROID_PASSWORD --repo revurpk/akshara    # asks for the password

Fingerprint: $(openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha256 | cut -d= -f2)
DONE
