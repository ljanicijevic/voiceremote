#!/bin/zsh
# Creates a self-signed "VoiceRemote Local Signing" code-signing identity in your login keychain.
# scripts/build.sh signs with it automatically, so macOS keeps VoiceRemote's Accessibility
# permission when you update and rebuild. It never leaves this Mac.
#
#   ./scripts/make-signing-cert.sh
#   security delete-identity -c "VoiceRemote Local Signing"    # to remove it again
set -euo pipefail
NAME="${CERT_NAME:-VoiceRemote Local Signing}"
KEYCHAIN="${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "\"$NAME\" already exists."
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF
# Apple's bundled LibreSSL produces a PKCS#12 file that `security` can import.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
pass=$(/usr/bin/openssl rand -hex 16)          # protects only the temporary .p12 file
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
  -out "$tmp/identity.p12" -passout "pass:$pass"
# -T lets codesign use the key without a keychain prompt.
security import "$tmp/identity.p12" -k "$KEYCHAIN" -f pkcs12 -P "$pass" -T /usr/bin/codesign >/dev/null
echo "Created \"$NAME\" in $(basename "$KEYCHAIN")."
