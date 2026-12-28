#!/usr/bin/env bash
set -euo pipefail

# Builds a Release `.ipa` without a developer signature, ready for SideStore or AltStore wireless sideloading (7-day auto-refresh).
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

# SideStore and AltStore read from the signature that the app and its widget share a folder, and set that up
# when they sign both again. Without it the app works, but the widget stays empty.
ENTITLEMENTS="${DERIVED_DIR}/DeskAppGroup.plist"
GROUP="$(/usr/libexec/PlistBuddy -c 'Print :DeskAppGroup' "${STAGE_DIR}/Desk.app/Info.plist")"
plutil -create xml1 "${ENTITLEMENTS}"
/usr/libexec/PlistBuddy \
  -c "Add :com.apple.security.application-groups array" \
  -c "Add :com.apple.security.application-groups:0 string ${GROUP}" "${ENTITLEMENTS}"
for bundle in "${STAGE_DIR}/Desk.app/PlugIns/DeskWidget.appex" "${STAGE_DIR}/Desk.app"; do
  codesign --force --sign - --entitlements "${ENTITLEMENTS}" "${bundle}"
done

(
  cd "${DERIVED_DIR}"
  zip -qr "${OUT_IPA}" Payload
)

echo "[desk-os] Created ${OUT_IPA}"
echo "[desk-os] AirDrop ${OUT_IPA} to your iPhone and open it in SideStore or AltStore."
