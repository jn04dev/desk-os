#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned Release `.ipa` ready for SideStore or AltStore wireless sideloading (7-day auto-refresh).
# For direct Xcode USB/Wi-Fi install with a Free Apple ID, open Desk.xcodeproj and press Cmd+R instead.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DIR="${ROOT_DIR}/DerivedData/ipa-build"
STAGE_DIR="${DERIVED_DIR}/Payload"
OUT_IPA="${ROOT_DIR}/Desk-sideload.ipa"

echo "[desk-os] Building Release iOS device binary..."
xcodebuild \
  -project "${ROOT_DIR}/Desk.xcodeproj" \
  -scheme Desk \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "${DERIVED_DIR}" \
  -skipPackagePluginValidation \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP_PATH="${DERIVED_DIR}/Build/Products/Release-iphoneos/Desk.app"
if [[ ! -d "${APP_PATH}" ]]; then
  echo "[desk-os] Expected app bundle missing at ${APP_PATH}" >&2
  exit 1
fi

rm -rf "${STAGE_DIR}" "${OUT_IPA}"
mkdir -p "${STAGE_DIR}"
cp -R "${APP_PATH}" "${STAGE_DIR}/Desk.app"

(
  cd "${DERIVED_DIR}"
  zip -qr "${OUT_IPA}" Payload
)

echo "[desk-os] Created ${OUT_IPA}"
echo "[desk-os] AirDrop ${OUT_IPA} to your iPhone and open it in SideStore or AltStore."
