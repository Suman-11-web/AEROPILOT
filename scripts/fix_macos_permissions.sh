#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERT_NAME="AeroPilot Local Dev"
APP_SRC="${ROOT_DIR}/app/build/AeroPilot.app"
APP_DST="/Applications/AeroPilot.app"
BUNDLE_ID="in.thesuman.aeropilot"

echo "==> [1/4] Checking for stable local signing certificate (${CERT_NAME})..."
if ! security find-identity -v -p codesigning 2>/dev/null | grep -q "${CERT_NAME}"; then
  echo "Creating self-signed Code Signing certificate '${CERT_NAME}' in your login keychain..."
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "${TMP_DIR}"' EXIT

  cat > "${TMP_DIR}/cert.cfg" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = codesign_ext
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}
O  = AeroPilot Local

[ codesign_ext ]
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
EOF

  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMP_DIR}/key.pem" \
    -out "${TMP_DIR}/cert.pem" \
    -days 3650 \
    -config "${TMP_DIR}/cert.cfg" 2>/dev/null

  openssl pkcs12 -export -legacy \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -out "${TMP_DIR}/cert.p12" \
    -passout pass:aeropilot 2>/dev/null \
  || openssl pkcs12 -export \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -out "${TMP_DIR}/cert.p12" \
    -passout pass:aeropilot 2>/dev/null

  LOGIN_KC="${HOME}/Library/Keychains/login.keychain-db"
  security import "${TMP_DIR}/cert.p12" -k "${LOGIN_KC}" -P aeropilot -T /usr/bin/codesign
  echo "Trusting '${CERT_NAME}' for Code Signing (macOS may prompt for your login password once)..."
  security add-trusted-cert -r trustRoot -p codeSign -k "${LOGIN_KC}" "${TMP_DIR}/cert.pem"
fi

echo "==> [2/4] Signing AeroPilot.app with '${CERT_NAME}' and installing to /Applications..."
pkill -x AeroPilot 2>/dev/null || true
pkill -f "aeropilot.cli serve" 2>/dev/null || true
sleep 0.3
codesign --force --deep --sign "${CERT_NAME}" "${APP_SRC}"
codesign --verify --deep --strict "${APP_SRC}"
rm -rf "${APP_DST}"
cp -R "${APP_SRC}" "${APP_DST}"

echo "==> [3/4] Clearing stale ad-hoc TCC permission entries for ${BUNDLE_ID}..."
tccutil reset ScreenCapture "${BUNDLE_ID}" || true
tccutil reset Accessibility "${BUNDLE_ID}" || true

echo "==> [4/4] Launching /Applications/AeroPilot.app..."
open "${APP_DST}"

echo ""
echo "Done! AeroPilot.app is now signed with '${CERT_NAME}'."
echo "Now toggle ON AeroPilot ONCE in:"
echo "  1. Privacy & Security -> Screen & System Audio Recording"
echo "  2. Privacy & Security -> Accessibility"
echo "(Remove any old duplicate AeroPilot rows with the '-' button if shown.)"
echo "After this one-time grant, future rebuilds will keep permissions permanently."
