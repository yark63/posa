#!/usr/bin/env bash
# Creates, once, a free signing key that stays on this Mac. Posa then keeps the same identity after each
# rebuild, so macOS remembers the folders it was allowed to read. Remove it: Keychain Access, "Posa Local Signing".
set -euo pipefail

NAME="Posa Local Signing"
KEYCHAIN="$(security default-keychain | sed 's/^[[:space:]]*"//;s/"$//')"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "\"$NAME\" already exists."
  exit 0
fi

umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS="$(openssl rand -hex 24)"
export PASS

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" \
  -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
  -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
# OpenSSL 3 needs -legacy for a file the macOS keychain can read; the system's LibreSSL does not know it
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout env:PASS 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -out "$WORK/id.p12" -passout env:PASS
# -x: the key cannot be exported again; -T: only codesign may use it
security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$PASS" -x -T /usr/bin/codesign >/dev/null
echo "\"$NAME\" created. The next build may ask once for the Mac password: choose \"Always Allow\"."
