#!/bin/bash
# One-time, per Mac: creates a local code-signing certificate called "TimeTracker Local Signing"
# in your login Keychain. build.sh signs the app with it, so macOS keeps TimeTracker's
# Accessibility permission across updates. (Without it, each build looks like a new app.)
set -euo pipefail
NAME="TimeTracker Local Signing"

if security find-certificate -c "$NAME" >/dev/null 2>&1; then
  echo "Already set up: \"$NAME\" is in your Keychain."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CNF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/identity.p12" -passout pass:timetracker 2>/dev/null
security import "$TMP/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" \
  -P timetracker -T /usr/bin/codesign >/dev/null

echo "Created \"$NAME\". Now run ./build.sh."
echo "The first build may ask whether codesign can use this key: click Always Allow."
echo "After that first build, turn TimeTracker on in Accessibility one last time; updates keep it from then on."
