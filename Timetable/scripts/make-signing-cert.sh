#!/bin/zsh
# Creates "Timetable Local Signing", a self-made code-signing certificate in your login keychain,
# so Timetable keeps the same identity between builds and macOS remembers its permissions.
# Safe to run more than once: it does nothing if the certificate already exists.
# To remove it later: Keychain Access → login → My Certificates → delete "Timetable Local Signing".
set -euo pipefail

NAME="Timetable Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "✓ \"$NAME\" already exists."
  security find-identity -p codesigning "$KEYCHAIN" | grep "$NAME" || true
  exit 0
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cd "$WORK"

cat > cert.cnf <<'EOF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Timetable Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 3650 -sha256 -config cert.cnf 2>/dev/null
openssl pkcs12 -export -inkey key.pem -in cert.pem -name "$NAME" -out identity.p12 -passout pass:timetable
# -T lets codesign use the key without a password prompt on every build.
security import identity.p12 -k "$KEYCHAIN" -P timetable -T /usr/bin/codesign

echo "✓ Created \"$NAME\" (valid 10 years)."
security find-identity -p codesigning "$KEYCHAIN" | grep "$NAME" || echo "(It's installed; macOS lists it as untrusted, which is fine for signing your own app.)"
