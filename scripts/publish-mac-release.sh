#!/usr/bin/env bash
set -euo pipefail

# Publishes a verified, Ed25519-signed Universal macOS release of Desk to GitHub Releases so
# Desk on Mac can update from the public feed when no paired Desk Server offers a newer build.
#
# Uploads to tag `desk-<version>` (created with --latest=false so it sits alongside the iOS IPA):
#   Desk-<version>-macOS-universal.zip, Desk-<version>-macOS-universal.dmg, desk-mac-latest.json
# Then uploads desk-mac-latest.json to the rolling tag `desk-mac-latest`, which the app polls at:
#   https://github.com/<repo>/releases/download/desk-mac-latest/desk-mac-latest.json
#
# The manifest uses the `desk-mac-release-v2` canonical payload, which signs the absolute
# `downloadUrl` and the SHA-256 of the release notes. `scripts/stage-mac-release.sh` (Desk Server,
# schema v1) is unaffected.
#
# Usage:
#   ./scripts/publish-mac-release.sh --repo <owner/repo> [--signing-key <pem>] [--bundle-id <id>]
#       [--src-dir <dir>] [--notes "<text>" | --notes-file <path>] [--skip-build] [--dry-run]
#
# Without --notes or --notes-file, the notes are the section of the built version in CHANGELOG.md.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAC_RELEASE_REPO="${MAC_RELEASE_REPO:-}"
SIGNING_KEY="${DESK_MAC_SIGNING_KEY:-${HOME}/.desk-v2/keys/mac-update-ed25519.key}"
EXPECTED_BUNDLE_ID="${DESK_MAC_BUNDLE_ID:-dev.jn04.desk.mac}"
SRC_DIR="${DESK_MAC_OUT_DIR:-${ROOT_DIR}/build/mac-dist}"
RELEASE_NOTES=""
NOTES_FILE=""
SKIP_BUILD=0
DRY_RUN=0
ROLLING_TAG="desk-mac-latest"
MANIFEST_NAME="desk-mac-latest.json"

usage() {
  cat <<'EOF'
Usage: ./scripts/publish-mac-release.sh --repo <owner/repo> [options]

Required (flag or env var; no personal default):
  --repo <owner/repo>        GitHub repository hosting the release feed (env: MAC_RELEASE_REPO)

Options:
  --signing-key <pem>        Ed25519 private key (default: ~/.desk-v2/keys/mac-update-ed25519.key,
                             env: DESK_MAC_SIGNING_KEY). Never commit or copy this key.
  --bundle-id <id>           Expected CFBundleIdentifier (default: $DESK_MAC_BUNDLE_ID or dev.jn04.desk.mac)
  --src-dir <dir>            Directory with Desk-macOS-universal.zip and .dmg (default: build/mac-dist)
  --notes "<text>"           Release notes shown in the in-app update sheet (signed)
  --notes-file <path>        Read the notes from a file. When it has "## <version>" headings, such as
                             CHANGELOG.md, only the section of the built version is used.
                             (default: that section of CHANGELOG.md)
  --skip-build               Reuse the existing build instead of running ./scripts/build-mac-app.sh
  --dry-run                  Validate and sign locally; never upload
  -h, --help                 Show this help text

Environment:
  DESK_FORBIDDEN_STRINGS_REGEX   Refuse to publish when the binary or manifest matches (case-insensitive)
EOF
}

die() {
  echo "[publish-mac] ERROR: $*" >&2
  exit 1
}

require_value() {
  if [[ $# -lt 2 || -z "${2}" ]]; then
    echo "[publish-mac] $1 requires a value" >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) require_value "$@"; MAC_RELEASE_REPO="$2"; shift 2 ;;
    --signing-key) require_value "$@"; SIGNING_KEY="$2"; shift 2 ;;
    --bundle-id) require_value "$@"; EXPECTED_BUNDLE_ID="$2"; shift 2 ;;
    --src-dir) require_value "$@"; SRC_DIR="$2"; shift 2 ;;
    --notes) require_value "$@"; RELEASE_NOTES="$2"; shift 2 ;;
    --notes-file) require_value "$@"; NOTES_FILE="$2"; shift 2 ;;
    --skip-build) SKIP_BUILD=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *)
      echo "[publish-mac] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -z "${MAC_RELEASE_REPO}" || ! "${MAC_RELEASE_REPO}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "[publish-mac] Missing or invalid --repo <owner/repo> (or MAC_RELEASE_REPO env var)." >&2
  usage >&2
  exit 2
fi
if [[ ! "${EXPECTED_BUNDLE_ID}" =~ ^[A-Za-z0-9.-]+$ ]]; then
  die "Invalid bundle ID: ${EXPECTED_BUNDLE_ID}"
fi

if [[ -n "${NOTES_FILE}" ]]; then
  [[ -z "${RELEASE_NOTES}" ]] || die "Use either --notes or --notes-file, not both"
  [[ -f "${NOTES_FILE}" ]] || die "Missing notes file: ${NOTES_FILE}"
fi

for tool in python3 ditto hdiutil lipo codesign strings shasum /usr/libexec/PlistBuddy; do
  command -v "${tool}" >/dev/null 2>&1 || die "Required tool not found: ${tool}"
done
if [[ "${DRY_RUN}" -eq 0 ]]; then
  command -v gh >/dev/null 2>&1 || die "GitHub CLI (gh) is required for a live publish."
  command -v curl >/dev/null 2>&1 || die "curl is required to verify the live publish."
fi

if [[ ! -f "${SIGNING_KEY}" || -L "${SIGNING_KEY}" ]]; then
  die "Missing or symlinked Ed25519 signing key at ${SIGNING_KEY}."
fi

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
  DESK_MAC_BUNDLE_ID="${EXPECTED_BUNDLE_ID}" DESK_MAC_OUT_DIR="${SRC_DIR}" "${ROOT_DIR}/scripts/build-mac-app.sh"
fi

SRC_ZIP="${SRC_DIR}/Desk-macOS-universal.zip"
SRC_DMG="${SRC_DIR}/Desk-macOS-universal.dmg"
[[ -f "${SRC_ZIP}" && ! -L "${SRC_ZIP}" ]] || die "Missing archive ${SRC_ZIP}. Run ./scripts/build-mac-app.sh first."
[[ -f "${SRC_DMG}" && ! -L "${SRC_DMG}" ]] || die "Missing disk image ${SRC_DMG}. Run ./scripts/build-mac-app.sh first."

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/desk-mac-publish.XXXXXX")"
MOUNT_POINT="${WORK_DIR}/dmg-mount"
ASSET_DIR="${WORK_DIR}/assets"
DMG_ATTACHED=0
cleanup() {
  if [[ "${DMG_ATTACHED}" -eq 1 ]]; then
    hdiutil detach "${MOUNT_POINT}" -quiet >/dev/null 2>&1 || hdiutil detach "${MOUNT_POINT}" -force -quiet >/dev/null 2>&1 || true
  fi
  if [[ -n "${WORK_DIR}" && -d "${WORK_DIR}" && "${WORK_DIR}" == */desk-mac-publish.* ]]; then
    rm -rf "${WORK_DIR}"
  fi
}
trap cleanup EXIT
mkdir -p "${ASSET_DIR}" "${MOUNT_POINT}"

plist_value() {
  /usr/libexec/PlistBuddy -c "Print :$2" "$1" 2>/dev/null || true
}

# Validates one Desk.app and prints "<version> <build> <minOS>" on success.
verify_app() {
  local app="$1" label="$2"
  [[ -d "${app}" && ! -L "${app}" ]] || die "${label}: Desk.app missing or symlinked at ${app}"
  local plist="${app}/Contents/Info.plist"
  [[ -f "${plist}" && ! -L "${plist}" ]] || die "${label}: Info.plist missing"

  local bundle_id version build min_os executable bin archs
  bundle_id="$(plist_value "${plist}" CFBundleIdentifier)"
  version="$(plist_value "${plist}" CFBundleShortVersionString)"
  build="$(plist_value "${plist}" CFBundleVersion)"
  min_os="$(plist_value "${plist}" LSMinimumSystemVersion)"
  executable="$(plist_value "${plist}" CFBundleExecutable)"

  [[ "${bundle_id}" == "${EXPECTED_BUNDLE_ID}" ]] || die "${label}: bundle ID '${bundle_id}' != expected '${EXPECTED_BUNDLE_ID}'"
  [[ "${version}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "${label}: invalid version '${version}'"
  [[ "${build}" =~ ^[1-9][0-9]*$ ]] || die "${label}: invalid build '${build}'"
  [[ "${min_os}" =~ ^[0-9]+(\.[0-9]+)*$ ]] || die "${label}: invalid LSMinimumSystemVersion '${min_os}'"
  [[ "${executable}" == "Desk" ]] || die "${label}: unexpected CFBundleExecutable '${executable}'"

  bin="${app}/Contents/MacOS/Desk"
  [[ -f "${bin}" && ! -L "${bin}" ]] || die "${label}: Mach-O executable missing"
  archs="$(lipo -archs "${bin}")"
  [[ " ${archs} " == *" arm64 "* && " ${archs} " == *" x86_64 "* ]] || die "${label}: not Universal (lipo: ${archs})"
  codesign --verify --deep --strict "${app}" >/dev/null 2>&1 || die "${label}: codesign --verify --deep --strict failed"

  if [[ -n "${DESK_FORBIDDEN_STRINGS_REGEX:-}" ]]; then
    # No `grep -q`: an early exit would SIGPIPE `strings` and, under pipefail, skip this gate.
    if strings "${bin}" | grep -iE -- "${DESK_FORBIDDEN_STRINGS_REGEX}" >/dev/null; then
      die "${label}: forbidden private string detected in Desk binary"
    fi
  fi
  echo "${version} ${build} ${min_os}"
}

echo "[publish-mac] Verifying ZIP ${SRC_ZIP}..."
ditto -x -k "${SRC_ZIP}" "${WORK_DIR}/zip-extract"
# Assign first: under `set -e` a failed command substitution only aborts the script in an assignment.
ZIP_INFO="$(verify_app "${WORK_DIR}/zip-extract/Desk.app" "ZIP")"
read -r ZIP_VERSION ZIP_BUILD MIN_OS <<<"${ZIP_INFO}"
ZIP_APP_PLIST="${WORK_DIR}/zip-extract/Desk.app/Contents/Info.plist"

echo "[publish-mac] Verifying DMG ${SRC_DMG}..."
hdiutil verify "${SRC_DMG}" >/dev/null 2>&1 || die "hdiutil verify failed for ${SRC_DMG}"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "${MOUNT_POINT}" "${SRC_DMG}" >/dev/null
DMG_ATTACHED=1
DMG_INFO="$(verify_app "${MOUNT_POINT}/Desk.app" "DMG")"
read -r DMG_VERSION DMG_BUILD _ <<<"${DMG_INFO}"
hdiutil detach "${MOUNT_POINT}" -quiet
DMG_ATTACHED=0

[[ "${ZIP_VERSION}" == "${DMG_VERSION}" && "${ZIP_BUILD}" == "${DMG_BUILD}" ]] \
  || die "ZIP (${ZIP_VERSION} (${ZIP_BUILD})) and DMG (${DMG_VERSION} (${DMG_BUILD})) differ"

VERSION="${ZIP_VERSION}"
BUILD="${ZIP_BUILD}"
TAG="desk-${VERSION}"
ASSET_ZIP="Desk-${VERSION}-macOS-universal.zip"
ASSET_DMG="Desk-${VERSION}-macOS-universal.dmg"
DOWNLOAD_URL="https://github.com/${MAC_RELEASE_REPO}/releases/download/${TAG}/${ASSET_ZIP}"
FEED_URL="https://github.com/${MAC_RELEASE_REPO}/releases/download/${ROLLING_TAG}/${MANIFEST_NAME}"
if [[ -n "${NOTES_FILE}" ]]; then
  RELEASE_NOTES="$(python3 "${ROOT_DIR}/scripts/release_notes.py" notes --version "${VERSION}" --file "${NOTES_FILE}")"
elif [[ -z "${RELEASE_NOTES}" ]]; then
  RELEASE_NOTES="$(python3 "${ROOT_DIR}/scripts/release_notes.py" notes --version "${VERSION}" || true)"
fi
if [[ -z "${RELEASE_NOTES}" ]]; then
  RELEASE_NOTES="Desk ${VERSION} (${BUILD}) for macOS: Universal build for Apple silicon and Intel Macs."
fi

cp -p "${SRC_ZIP}" "${ASSET_DIR}/${ASSET_ZIP}"
cp -p "${SRC_DMG}" "${ASSET_DIR}/${ASSET_DMG}"
chmod 0644 "${ASSET_DIR}/${ASSET_ZIP}" "${ASSET_DIR}/${ASSET_DMG}"

python3 - "${ASSET_DIR}/${ASSET_ZIP}" "${ASSET_DIR}/${MANIFEST_NAME}" "${SIGNING_KEY}" "${EXPECTED_BUNDLE_ID}" \
  "${VERSION}" "${BUILD}" "${MIN_OS}" "${ASSET_ZIP}" "${DOWNLOAD_URL}" "${FEED_URL}" "${RELEASE_NOTES}" \
  "${ZIP_APP_PLIST}" "${ROOT_DIR}" <<'PY'
import base64
import datetime
import hashlib
import json
import os
import pathlib
import plistlib
import re
import stat
import subprocess
import sys
import tempfile

(zip_path, manifest_path, key_path, bundle_id, version, build, min_os, filename,
 download_url, feed_url, notes, app_plist_path, root_dir) = sys.argv[1:]
zip_path = pathlib.Path(zip_path)
manifest_path = pathlib.Path(manifest_path)
key_path = pathlib.Path(key_path)
root = pathlib.Path(root_dir)
build = int(build)
notes = notes.strip()
schema = "desk-mac-release-v2"
max_zip_bytes = 250 * 1024 * 1024

key_stat = os.lstat(key_path)
if not stat.S_ISREG(key_stat.st_mode):
    raise SystemExit(f"Signing key is not a regular file: {key_path}")
if key_stat.st_uid != os.geteuid():
    raise SystemExit(f"Signing key is not owned by the current user: {key_path}")
if (stat.S_IMODE(key_stat.st_mode) & 0o077) != 0:
    raise SystemExit(f"Signing key mode {oct(stat.S_IMODE(key_stat.st_mode))} is too open; run chmod 0600 {key_path}")

# What the built app will trust and fetch: Info.plist overrides first, then the source defaults.
with open(app_plist_path, "rb") as f:
    app_info = plistlib.load(f)
manager_src = (root / "DeskMacApp/Services/MacUpdateManager.swift").read_text(encoding="utf-8")
feed_src = (root / "Packages/DeskCore/Sources/DeskCore/Models/MacRemoteUpdateFeed.swift").read_text(encoding="utf-8")

if app_info.get("DeskMacUpdateKeyId") and app_info.get("DeskMacUpdatePublicKey"):
    trusted_key_ids = {str(app_info["DeskMacUpdateKeyId"]).strip()}
else:
    trusted_key_ids = set(re.findall(r'"(ed25519-[0-9a-f]{16})"\s*:', manager_src))
if not trusted_key_ids:
    raise SystemExit("Could not determine the release keys trusted by the built app")

def source_default(name: str) -> str:
    m = re.search(name + r'\s*=\s*\n?\s*"([^"]+)"', feed_src)
    if not m:
        raise SystemExit(f"Could not read {name} from MacRemoteUpdateFeed.swift")
    return m.group(1)

app_feed_url = str(app_info.get("DeskMacUpdateFeedURL", source_default("defaultManifestURLString"))).strip()
app_prefix = str(app_info.get("DeskMacUpdateAllowedDownloadPrefix", source_default("defaultAllowedDownloadPrefix"))).strip()
if app_feed_url != feed_url:
    raise SystemExit(
        f"The built app polls {app_feed_url!r}, but this publish writes {feed_url!r}. "
        "Set DeskMacUpdateFeedURL / DeskMacUpdateAllowedDownloadPrefix in Info.plist for this repo."
    )
if not re.fullmatch(r"https://[a-z0-9.-]+(/[A-Za-z0-9._-]+)*/", app_prefix) or "/../" in app_prefix or "/./" in app_prefix:
    raise SystemExit(f"The built app's allowed download prefix {app_prefix!r} is invalid; the app would disable the feed")
if not download_url.startswith(app_prefix):
    raise SystemExit(f"downloadUrl {download_url!r} is outside the app's allowed prefix {app_prefix!r}")

# Mirror the app's strict URL rules (MacRemoteUpdateFeed.parseStrictHTTPS).
segment = r"[A-Za-z0-9._-]+"
if not re.fullmatch(r"https://[a-z0-9.-]+(/" + segment + r")+", download_url) or "/../" in download_url or "/./" in download_url:
    raise SystemExit(f"downloadUrl fails strict validation: {download_url!r}")
if download_url.rsplit("/", 1)[-1] != filename:
    raise SystemExit("downloadUrl must end with the signed filename")
if not re.fullmatch(r"[A-Za-z0-9._-]+\.zip", filename) or filename.startswith(".") or ".." in filename:
    raise SystemExit(f"Invalid filename {filename!r}")

hasher = hashlib.sha256()
with zip_path.open("rb") as f:
    for chunk in iter(lambda: f.read(65536), b""):
        hasher.update(chunk)
sha256_hex = hasher.hexdigest()
size_bytes = zip_path.stat().st_size
if not (0 < size_bytes <= max_zip_bytes):
    raise SystemExit(f"Archive size {size_bytes} is outside 1..{max_zip_bytes} bytes")
notes_sha256 = hashlib.sha256(notes.encode("utf-8")).hexdigest()
signed_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def canonical_payload(key_id: str) -> bytes:
    fields = [
        ("bundleId", bundle_id),
        ("version", version),
        ("build", str(build)),
        ("minOsVersion", min_os),
        ("arch", "arm64,x86_64"),
        ("filename", filename),
        ("downloadUrl", download_url),
        ("sha256", sha256_hex),
        ("sizeBytes", str(size_bytes)),
        ("notesSha256", notes_sha256),
        ("keyId", key_id),
        ("signedAt", signed_at),
    ]
    for name, value in fields:
        if "\n" in value or "\r" in value:
            raise SystemExit(f"Disallowed newline in signed field: {name}")
    return "\n".join([schema] + [f"{k}={v}" for k, v in fields]).encode("utf-8")


def sign(key: pathlib.Path) -> tuple[str, str]:
    try:
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric import ed25519

        priv = serialization.load_pem_private_key(key.read_bytes(), password=None)
        if not isinstance(priv, ed25519.Ed25519PrivateKey):
            raise SystemExit("Signing key is not an Ed25519 private key")
        pub_raw = priv.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        key_id = "ed25519-" + hashlib.sha256(pub_raw).hexdigest()[:16]
        payload = canonical_payload(key_id)
        sig = priv.sign(payload)
        priv.public_key().verify(sig, payload)
        return key_id, base64.b64encode(sig).decode("ascii")
    except ImportError:
        pub_der = subprocess.check_output(["openssl", "pkey", "-in", str(key), "-pubout", "-outform", "DER"], stderr=subprocess.PIPE)
        # Ed25519 SubjectPublicKeyInfo: fixed 12-byte prefix + 32-byte raw key.
        if len(pub_der) != 44 or pub_der[:12] != bytes.fromhex("302a300506032b6570032100"):
            raise SystemExit("Unexpected Ed25519 public key encoding")
        key_id = "ed25519-" + hashlib.sha256(pub_der[-32:]).hexdigest()[:16]
        payload = canonical_payload(key_id)
        with tempfile.TemporaryDirectory() as td:
            msg, sig_file, pub_file = (pathlib.Path(td) / n for n in ("msg.bin", "sig.bin", "pub.der"))
            msg.write_bytes(payload)
            pub_file.write_bytes(pub_der)
            subprocess.check_call(["openssl", "pkeyutl", "-sign", "-inkey", str(key), "-rawin", "-in", str(msg), "-out", str(sig_file)], stderr=subprocess.PIPE)
            subprocess.check_call(
                ["openssl", "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(pub_file), "-rawin", "-in", str(msg), "-sigfile", str(sig_file)],
                stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
            )
            sig = sig_file.read_bytes()
        if len(sig) != 64:
            raise SystemExit(f"Unexpected Ed25519 signature length: {len(sig)}")
        return key_id, base64.b64encode(sig).decode("ascii")


key_id, signature = sign(key_path)
if key_id not in trusted_key_ids:
    raise SystemExit(f"Signing key {key_id} is not trusted by the built app ({sorted(trusted_key_ids)})")

manifest = {
    "schema": schema,
    "version": version,
    "build": build,
    "bundleId": bundle_id,
    "minOsVersion": min_os,
    "arch": ["arm64", "x86_64"],
    "filename": filename,
    "sha256": sha256_hex,
    "sizeBytes": size_bytes,
    "publishedAt": signed_at,
    "notes": notes,
    "downloadUrl": download_url,
    "signature": signature,
    "keyId": key_id,
    "signedAt": signed_at,
}

forbidden = os.environ.get("DESK_FORBIDDEN_STRINGS_REGEX", "")
if forbidden:
    # bundleId is exempt: it must equal the installed app's identifier.
    scanned = json.dumps({k: v for k, v in manifest.items() if k != "bundleId"})
    if re.search(forbidden, scanned, re.IGNORECASE):
        raise SystemExit("Refusing to publish: forbidden private string detected in the manifest")

text = json.dumps(manifest, indent=2) + "\n"
if len(text.encode("utf-8")) > 64 * 1024:
    raise SystemExit("Manifest exceeds the app's 64 KiB limit")
manifest_path.write_text(text, encoding="utf-8")
os.chmod(manifest_path, 0o644)
print(f"[publish-mac] Signed {schema}: Desk {version} ({build}), {size_bytes} bytes, sha256={sha256_hex}, keyId={key_id}")
PY

MANIFEST_SHA="$(shasum -a 256 "${ASSET_DIR}/${MANIFEST_NAME}" | awk '{print $1}')"
ZIP_SHA="$(shasum -a 256 "${ASSET_DIR}/${ASSET_ZIP}" | awk '{print $1}')"

echo "[publish-mac] Verified Universal macOS release:"
echo "  Bundle ID:   ${EXPECTED_BUNDLE_ID}"
echo "  Version:     ${VERSION} (${BUILD}), macOS ${MIN_OS}+"
echo "  ZIP:         ${ASSET_ZIP} (sha256 ${ZIP_SHA})"
echo "  DMG:         ${ASSET_DMG}"
echo "  Repo:        ${MAC_RELEASE_REPO} (tag ${TAG}, rolling ${ROLLING_TAG})"
echo "  downloadUrl: ${DOWNLOAD_URL}"
echo "  Feed:        ${FEED_URL}"

# Keep a copy of the signed manifest next to the build for inspection.
cp "${ASSET_DIR}/${MANIFEST_NAME}" "${SRC_DIR}/.${MANIFEST_NAME}.tmp.$$"
mv -f "${SRC_DIR}/.${MANIFEST_NAME}.tmp.$$" "${SRC_DIR}/${MANIFEST_NAME}"
echo "  Manifest:    ${SRC_DIR}/${MANIFEST_NAME}"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[publish-mac] Dry run complete; nothing uploaded."
  exit 0
fi

gh auth status >/dev/null 2>&1 || die "gh is not authenticated."

# 1) Versioned assets first, so the rolling manifest never points at a missing archive.
if gh release view "${TAG}" -R "${MAC_RELEASE_REPO}" >/dev/null 2>&1; then
  gh release upload "${TAG}" "${ASSET_DIR}/${ASSET_ZIP}" "${ASSET_DIR}/${ASSET_DMG}" "${ASSET_DIR}/${MANIFEST_NAME}" \
    --clobber -R "${MAC_RELEASE_REPO}"
else
  gh release create "${TAG}" "${ASSET_DIR}/${ASSET_ZIP}" "${ASSET_DIR}/${ASSET_DMG}" "${ASSET_DIR}/${MANIFEST_NAME}" \
    -R "${MAC_RELEASE_REPO}" \
    --title "Desk ${VERSION}" \
    --notes "${RELEASE_NOTES}" \
    --latest=false
fi

fetch_sha() {
  curl -fsSL --proto '=https' --proto-redir '=https' --max-redirs 5 --connect-timeout 15 --max-time 300 "$1" \
    | shasum -a 256 | awk '{print $1}'
}

verify_remote() {
  local url="$1" expected="$2" label="$3" attempt actual=""
  for attempt in 1 2 3 4 5; do
    actual="$(fetch_sha "${url}" 2>/dev/null || true)"
    if [[ "${actual}" == "${expected}" ]]; then
      echo "[publish-mac] Verified live ${label}: ${url}"
      return 0
    fi
    sleep $((attempt * 3))
  done
  die "Live ${label} at ${url} does not match (got '${actual}', expected '${expected}')"
}

verify_remote "${DOWNLOAD_URL}" "${ZIP_SHA}" "archive"

# 2) Rolling feed manifest last.
if gh release view "${ROLLING_TAG}" -R "${MAC_RELEASE_REPO}" >/dev/null 2>&1; then
  gh release upload "${ROLLING_TAG}" "${ASSET_DIR}/${MANIFEST_NAME}" --clobber -R "${MAC_RELEASE_REPO}"
  gh release edit "${ROLLING_TAG}" --title "Desk macOS Latest (${VERSION})" --notes "${RELEASE_NOTES}" -R "${MAC_RELEASE_REPO}"
else
  gh release create "${ROLLING_TAG}" "${ASSET_DIR}/${MANIFEST_NAME}" \
    -R "${MAC_RELEASE_REPO}" \
    --title "Desk macOS Latest (${VERSION})" \
    --notes "${RELEASE_NOTES}" \
    --latest=false
fi

verify_remote "${FEED_URL}" "${MANIFEST_SHA}" "feed manifest"

echo "[publish-mac] Published Desk ${VERSION} (${BUILD}) for macOS:"
echo "  https://github.com/${MAC_RELEASE_REPO}/releases/tag/${TAG}"
echo "  ${FEED_URL}"
