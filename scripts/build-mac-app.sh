#!/usr/bin/env bash
set -euo pipefail

# Builds a Universal macOS Release `Desk.app` (arm64 + x86_64, macOS 15.0 Sequoia+)
# targeting both Apple Silicon and Intel Macs,
# verifies both slices with `lipo -info`, embeds Desk Server with its own Node and Herdr for Apple Silicon
# (`embed-backend.sh`, checked by `verify-bundle.sh`), and packages `.zip` and `.dmg` artifacts.
#
#   CODESIGN_IDENTITY       who signs, for example "Developer ID Application: Name (TEAMID)"; ad-hoc when not set
#   NOTARY_PROFILE          notarize and staple with this `xcrun notarytool store-credentials` profile
#   DESK_MAC_EMBED_BACKEND  0 leaves Desk Server, Node and Herdr out
#   DESK_MAC_PREBUILT_APP   package this Desk.app instead of building one
#
# Signing:
#   - For remote Tailscale Touch ID / Password Data Protection Keychain sealing, build with
#     Xcode Automatic Signing (`DESK_MAC_USE_XCODE_SIGNING=1` after setting DEVELOPMENT_TEAM in
#     Config/Local.xcconfig or Config/LocalMac.xcconfig, and enabling Keychain Sharing in Xcode
#     Signing & Capabilities so Xcode embeds a Mac provisioning profile).
#   - Default local build compiles unsigned (`CODE_SIGNING_ALLOWED=NO`) and signs nested binaries
#     and the bundle with Hardened Runtime (`--options runtime`) for local verification.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DIR="${DESK_MAC_DERIVED_DATA:-${ROOT_DIR}/DerivedData/mac-build}"
OUT_DIR="${DESK_MAC_OUT_DIR:-${ROOT_DIR}/build/mac-dist}"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-${DESK_MAC_SIGN_IDENTITY:--}}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
EMBED_BACKEND="${DESK_MAC_EMBED_BACKEND:-1}"
PREBUILT_APP="${DESK_MAC_PREBUILT_APP:-}"
USE_XCODE_SIGNING="${DESK_MAC_USE_XCODE_SIGNING:-0}"
EXPECTED_BUNDLE_ID="${DESK_MAC_BUNDLE_ID:-dev.jn04.desk.mac}"

# Said before the long build, not after it.
if [[ -n "${NOTARY_PROFILE}" && ( "${SIGN_IDENTITY}" == "-" || "${USE_XCODE_SIGNING}" == "1" ) ]]; then
  echo "[desk-mac] ERROR: NOTARY_PROFILE needs a Developer ID in CODESIGN_IDENTITY, and no DESK_MAC_USE_XCODE_SIGNING." >&2
  exit 1
fi

if [[ -z "${OUT_DIR}" || "${OUT_DIR}" == "/" || "${OUT_DIR}" == "${HOME}" ]]; then
  echo "[desk-mac] ERROR: Unsafe OUT_DIR: '${OUT_DIR}'" >&2
  exit 1
fi
mkdir -p "${DERIVED_DIR}" "${OUT_DIR}"

PKG_CACHE_ARGS=()
if [[ -d "${ROOT_DIR}/DerivedData/SourcePackages" ]]; then
  PKG_CACHE_ARGS=(-clonedSourcePackagesDirPath "${ROOT_DIR}/DerivedData/SourcePackages")
fi

echo "[desk-mac] Building Universal Release DeskMac (arm64 + x86_64, macOS 15.0+)..."
if [[ -n "${PREBUILT_APP}" ]]; then
  echo "[desk-mac] Using ${PREBUILT_APP} instead of a new build."
elif [[ "${USE_XCODE_SIGNING}" == "1" ]]; then
  xcodebuild \
    -project "${ROOT_DIR}/Desk.xcodeproj" \
    -scheme DeskMac \
    -configuration Release \
    -sdk macosx \
    -derivedDataPath "${DERIVED_DIR}" \
    ${PKG_CACHE_ARGS[@]+"${PKG_CACHE_ARGS[@]}"} \
    -allowProvisioningUpdates \
    -skipPackagePluginValidation \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    MACOSX_DEPLOYMENT_TARGET=15.0 \
    build
else
  xcodebuild \
    -project "${ROOT_DIR}/Desk.xcodeproj" \
    -scheme DeskMac \
    -configuration Release \
    -sdk macosx \
    -derivedDataPath "${DERIVED_DIR}" \
    ${PKG_CACHE_ARGS[@]+"${PKG_CACHE_ARGS[@]}"} \
    -skipPackagePluginValidation \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    MACOSX_DEPLOYMENT_TARGET=15.0 \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    build
fi

BUILT_APP="${PREBUILT_APP:-${DERIVED_DIR}/Build/Products/Release/Desk.app}"
if [[ ! -d "${BUILT_APP}" ]]; then
  echo "[desk-mac] Expected app bundle missing at ${BUILT_APP}" >&2
  exit 1
fi

BUILT_BIN="${BUILT_APP}/Contents/MacOS/Desk"
if [[ ! -f "${BUILT_BIN}" ]]; then
  echo "[desk-mac] Expected Mach-O binary missing at ${BUILT_BIN}" >&2
  exit 1
fi

LIPO_OUT="$(lipo -info "${BUILT_BIN}")"
echo "[desk-mac] ${LIPO_OUT}"
if [[ "${LIPO_OUT}" != *"arm64"* || "${LIPO_OUT}" != *"x86_64"* ]]; then
  echo "[desk-mac] ERROR: Binary is not Universal (missing arm64 or x86_64): ${LIPO_OUT}" >&2
  exit 1
fi

STAGE_APP="${OUT_DIR}/Desk.app"
OUT_ZIP="${OUT_DIR}/Desk-macOS-universal.zip"
OUT_DMG="${OUT_DIR}/Desk-macOS-universal.dmg"
OUT_MANIFEST="${OUT_DIR}/latest.json"
DMG_STAGE="${OUT_DIR}/dmg-stage"

rm -rf "${STAGE_APP}" "${OUT_ZIP}" "${OUT_DMG}" "${OUT_MANIFEST}" "${DMG_STAGE}"
ditto "${BUILT_APP}" "${STAGE_APP}"

if [[ "${USE_XCODE_SIGNING}" == "1" ]]; then
  # Xcode chose the certificate. The helpers get the same one, or the updater would refuse the app.
  SIGN_IDENTITY="$(codesign --display --verbose=2 "${STAGE_APP}" 2>&1 | sed -n 's/^Authority=//p' | head -n 1)"
  SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi
if [[ "${EMBED_BACKEND}" == "1" ]]; then
  CODESIGN_IDENTITY="${SIGN_IDENTITY}" "${ROOT_DIR}/scripts/embed-backend.sh" "${STAGE_APP}"
fi

SIGN_ARGS=(--force --options runtime --sign "${SIGN_IDENTITY}")
# Apple notarizes only signatures with its own time stamp, and an ad-hoc signature cannot have one.
if [[ "${SIGN_IDENTITY}" != "-" ]]; then SIGN_ARGS+=(--timestamp); fi
if [[ "${USE_XCODE_SIGNING}" != "1" ]]; then
  echo "[desk-mac] Signing nested binaries and Universal bundle with Hardened Runtime (${SIGN_IDENTITY})..."
  if [[ -d "${STAGE_APP}/Contents/Frameworks" ]]; then
    find "${STAGE_APP}/Contents/Frameworks" -maxdepth 2 \( -name "*.dylib" -o -name "*.framework" \) -print0 \
      | while IFS= read -r -d '' nested; do
          codesign "${SIGN_ARGS[@]}" "${nested}"
        done
  fi
  codesign "${SIGN_ARGS[@]}" --entitlements "${ROOT_DIR}/DeskMacApp/DeskMac.entitlements" "${STAGE_APP}"
  if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    echo "[desk-mac] Note: Ad-hoc signed (-). For remote Touch ID / Password Data Protection Keychain sealing, build with DESK_MAC_USE_XCODE_SIGNING=1 (or open Desk.xcodeproj in Xcode with your Apple Team ID)."
  fi
elif [[ "${EMBED_BACKEND}" == "1" ]]; then
  # The new files broke the seal that Xcode made. This makes it again with what Xcode chose.
  codesign "${SIGN_ARGS[@]}" --preserve-metadata=identifier,entitlements "${STAGE_APP}"
fi

VERIFY_ARGS=()
if [[ "${SIGN_IDENTITY}" == "Developer ID Application:"* || -n "${NOTARY_PROFILE}" ]]; then VERIFY_ARGS+=(--developer-id); fi
verify_backend() {
  if [[ "${EMBED_BACKEND}" == "1" ]]; then "${ROOT_DIR}/scripts/verify-bundle.sh" "$@" "${STAGE_APP}"; fi
}
verify_backend ${VERIFY_ARGS[@]+"${VERIFY_ARGS[@]}"}

# Sends a file to Apple and waits for the answer. Ends the build when Apple refuses it.
notarize() {
  local answer="${OUT_DIR}/notary-answer.json" id
  echo "[desk-mac] Notarizing $(basename "$1"), which can take some minutes..."
  xcrun notarytool submit "$1" --keychain-profile "${NOTARY_PROFILE}" --wait --output-format json >"${answer}" || true
  if ! grep -Eq '"status" *: *"Accepted"' "${answer}"; then
    echo "[desk-mac] ERROR: Apple did not accept $(basename "$1"):" >&2
    cat "${answer}" >&2
    id="$(sed -nE 's/.*"id" *: *"([^"]+)".*/\1/p' "${answer}" | head -n 1)"
    if [[ -n "${id}" ]]; then xcrun notarytool log "${id}" --keychain-profile "${NOTARY_PROFILE}" >&2 || true; fi
    exit 1
  fi
  rm -f "${answer}"
}
if [[ -n "${NOTARY_PROFILE}" ]]; then
  NOTARY_ZIP="${OUT_DIR}/notary-upload.zip"
  ditto -c -k --keepParent "${STAGE_APP}" "${NOTARY_ZIP}"
  notarize "${NOTARY_ZIP}"
  rm -f "${NOTARY_ZIP}"
  # Into the app before it is packed, so that it opens on a Mac without internet too.
  xcrun stapler staple "${STAGE_APP}"
  verify_backend --notarized
fi

echo "[desk-mac] Creating Universal ZIP at ${OUT_ZIP}..."
ditto -c -k --sequesterRsrc --keepParent "${STAGE_APP}" "${OUT_ZIP}"

echo "[desk-mac] Generating verified release manifest at ${OUT_MANIFEST}..."
python3 - "${STAGE_APP}/Contents/Info.plist" "${OUT_ZIP}" "${OUT_MANIFEST}" "$(lipo -archs "${STAGE_APP}/Contents/MacOS/Desk")" "${EXPECTED_BUNDLE_ID}" <<'PY'
import datetime
import hashlib
import json
import os
import pathlib
import plistlib
import sys

plist_path = pathlib.Path(sys.argv[1])
zip_path = pathlib.Path(sys.argv[2])
manifest_path = pathlib.Path(sys.argv[3])
raw_archs = sys.argv[4].split()
expected_bundle_id = sys.argv[5].strip()

with plist_path.open("rb") as f:
    info = plistlib.load(f)

version = str(info.get("CFBundleShortVersionString", "")).strip()
build_raw = str(info.get("CFBundleVersion", "")).strip()
bundle_id = str(info.get("CFBundleIdentifier", "")).strip()
min_os = str(info.get("LSMinimumSystemVersion", "")).strip()

if not version or not build_raw.isdigit() or int(build_raw) <= 0:
    raise SystemExit(f"Invalid Info.plist version/build: version={version!r}, build={build_raw!r}")
if bundle_id != expected_bundle_id:
    raise SystemExit(f"Unexpected CFBundleIdentifier: {bundle_id!r} (expected {expected_bundle_id!r})")
if not min_os:
    raise SystemExit("Missing LSMinimumSystemVersion in Info.plist")

archs = [a for a in ("arm64", "x86_64") if a in raw_archs]
if archs != ["arm64", "x86_64"]:
    raise SystemExit(f"Expected Universal arm64 + x86_64 slices, got {raw_archs!r}")

hasher = hashlib.sha256()
with zip_path.open("rb") as f:
    while True:
        chunk = f.read(65536)
        if not chunk:
            break
        hasher.update(chunk)
sha256_hex = hasher.hexdigest()
size_bytes = zip_path.stat().st_size

payload = {
    "version": version,
    "build": int(build_raw),
    "bundleId": bundle_id,
    "minOsVersion": min_os,
    "arch": archs,
    "filename": zip_path.name,
    "sha256": sha256_hex,
    "sizeBytes": size_bytes,
    "publishedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "notes": os.environ.get("DESK_MAC_RELEASE_NOTES", "").strip(),
    "downloadPath": "/api/releases/mac/download",
}

tmp_path = manifest_path.with_name(f".{manifest_path.name}.tmp.{os.getpid()}")
tmp_path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
os.replace(tmp_path, manifest_path)
print(f"[desk-mac] Manifest: v{version} ({build_raw}), {size_bytes} bytes, sha256={sha256_hex}")
PY

echo "[desk-mac] Creating Universal DMG at ${OUT_DMG}..."
mkdir -p "${DMG_STAGE}"
ditto "${STAGE_APP}" "${DMG_STAGE}/Desk.app"
ln -s /Applications "${DMG_STAGE}/Applications"
hdiutil create \
  -volname "Desk" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDZO \
  "${OUT_DMG}" >/dev/null
rm -rf "${DMG_STAGE}"
if [[ "${SIGN_IDENTITY}" != "-" ]]; then
  codesign --force --timestamp --sign "${SIGN_IDENTITY}" "${OUT_DMG}"
fi
if [[ -n "${NOTARY_PROFILE}" ]]; then
  notarize "${OUT_DMG}"
  xcrun stapler staple "${OUT_DMG}"
fi

echo "[desk-mac] Verified Universal macOS deliverables:"
echo "  App:      ${STAGE_APP}"
echo "  ZIP:      ${OUT_ZIP}"
echo "  Manifest: ${OUT_MANIFEST}"
echo "  DMG:      ${OUT_DMG}"
echo "  Arch:     $(lipo -info "${STAGE_APP}/Contents/MacOS/Desk")"
