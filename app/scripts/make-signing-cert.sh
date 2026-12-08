#!/bin/bash
# Creates the self-signed code signing identity "Kappe Development" in the login keychain
# (decision 17). Idempotent: does nothing if the identity already exists.
# macOS may show its own dialog (keychain password / trust settings); answer it there.
set -euo pipefail

NAME="Kappe Development"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL="$(command -v openssl)"

existing() { security find-identity -v -p codesigning "$KEYCHAIN" | grep "\"$NAME\"" || true; }

if [[ -n "$(existing)" ]]; then
  echo "Identity \"$NAME\" already exists:"
  existing
  exit 0
fi

# Remove a half-finished earlier attempt (certificate without trust or key), if any.
if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "Found certificate \"$NAME\" that is not a valid signing identity yet; trusting it."
else
  WORK="$(mktemp -d)"
  trap 'rm -rf "$WORK"' EXIT
  cat > "$WORK/cert.cnf" <<CNF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
O = Vissor
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CNF
  echo "Creating key and certificate (valid 20 years) ..."
  "$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 7300 -nodes \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf" 2>/dev/null

  PASS="kappe-$(uuidgen)"
  # -legacy: macOS 'security import' reads only the older PKCS#12 encryption.
  "$OPENSSL" pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -out "$WORK/identity.p12" -passout "pass:$PASS"

  echo "Importing into the login keychain (codesign may use the key) ..."
  security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$PASS" -T /usr/bin/codesign -f pkcs12
fi

CERT_PEM="$(mktemp -t kappe-cert).pem"
security find-certificate -c "$NAME" -p "$KEYCHAIN" > "$CERT_PEM"
echo "Trusting the certificate for code signing (macOS asks for your password) ..."
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$CERT_PEM"
rm -f "$CERT_PEM"

echo "Done:"
existing
