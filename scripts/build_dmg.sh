#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-3.1.0}"
APP_NAME="AeroPilot"
BUILD_DIR="${ROOT_DIR}/app/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
DIST_DIR="${ROOT_DIR}/dist"
STAGE_DIR="${DIST_DIR}/dmg_stage"
DMG_NAME="${APP_NAME}-v${VERSION}-macos.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

echo "==> [1/5] Compiling native Swift 6 ${APP_NAME}.app (v${VERSION})..."
rm -rf "${APP_BUNDLE}" "${STAGE_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources/brain" "${DIST_DIR}"

swiftc -O -swift-version 6 \
  -framework AppKit \
  -framework SwiftUI \
  -framework Combine \
  -framework CoreGraphics \
  -framework CoreMedia \
  -framework CoreVideo \
  -framework ApplicationServices \
  -framework ScreenCaptureKit \
  -framework Vision \
  -framework AVFoundation \
  -framework Speech \
  -framework Security \
  -framework Carbon \
  -framework UniformTypeIdentifiers \
  "${ROOT_DIR}"/app/Sources/AeroPilotApp/*.swift \
  -o "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

cp "${ROOT_DIR}/app/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
chmod +x "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"

echo "==> [2/5] Embedding Python Brain into ${APP_NAME}.app/Contents/Resources/brain..."
cp -R "${ROOT_DIR}/aeropilot" "${APP_BUNDLE}/Contents/Resources/brain/aeropilot"
find "${APP_BUNDLE}/Contents/Resources/brain" -name "__pycache__" -type d -exec rm -rf {} + 2>/dev/null || true

echo "==> [3/5] Signing ${APP_NAME}.app..."
SIGN_IDENTITY="${AEROPILOT_SIGN_IDENTITY:-}"
if [ -z "${SIGN_IDENTITY}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/AeroPilot|Apple Development|Developer ID Application/{print $2; exit}' || true)"
fi
if [ -n "${SIGN_IDENTITY}" ]; then
  echo "Using stable signing identity: ${SIGN_IDENTITY}"
  codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}" || codesign --force --deep --sign - "${APP_BUNDLE}" || true
else
  echo "No local signing certificate found — using ad-hoc signature"
  codesign --force --deep --sign - "${APP_BUNDLE}" || true
fi

echo "==> [4/5] Staging drag-to-Applications DMG layout..."
mkdir -p "${STAGE_DIR}"
cp -R "${APP_BUNDLE}" "${STAGE_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGE_DIR}/Applications"
cp "${ROOT_DIR}/README.md" "${STAGE_DIR}/README.txt"

echo "==> [5/5] Building compressed macOS DMG: ${DMG_PATH}..."
rm -f "${DMG_PATH}" "${DMG_PATH}.sha256"
if diskutil image create from "${STAGE_DIR}" --volumeName "${APP_NAME} v${VERSION}" --format UDZO "${DMG_PATH}" 2>/dev/null; then
  echo "Created DMG via diskutil image create"
elif hdiutil create -volname "${APP_NAME} v${VERSION}" -srcfolder "${STAGE_DIR}" -ov -format UDZO "${DMG_PATH}" 2>/dev/null; then
  echo "Created DMG via hdiutil create"
else
  echo "DMG device unavailable in sandbox — building ready-to-install zip archive..."
  DMG_PATH="${DIST_DIR}/${APP_NAME}-v${VERSION}-macos.zip"
  rm -f "${DMG_PATH}" "${DMG_PATH}.sha256"
  (cd "${STAGE_DIR}" && zip -r -y "${DMG_PATH}" .)
fi

shasum -a 256 "${DMG_PATH}" > "${DMG_PATH}.sha256"
rm -rf "${STAGE_DIR}"

echo "==> Done!"
ls -lh "${DMG_PATH}" "${DMG_PATH}.sha256"
