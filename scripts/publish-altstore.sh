#!/usr/bin/env bash
set -euo pipefail

# Builds Desk-sideload.ipa (with AppIcon verified), publishes a GitHub Release on
# an explicitly specified AltStore source repository, and updates apps.json.
#
# Required arguments (or matching environment variables):
#   --repo <owner/repo>              (or ALTSTORE_REPO)
#   --author "Name <email@host>"     (or ALTSTORE_AUTHOR, or --author-name + --author-email)
#
# Usage:
#   ./scripts/publish-altstore.sh --repo owner/altstore-repo --author "Your Name <you@example.com>" [--notes "..."] [--skip-build] [--dry-run]

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ALTSTORE_REPO="${ALTSTORE_REPO:-}"
ALTSTORE_AUTHOR="${ALTSTORE_AUTHOR:-}"
ALTSTORE_AUTHOR_NAME="${ALTSTORE_AUTHOR_NAME:-}"
ALTSTORE_AUTHOR_EMAIL="${ALTSTORE_AUTHOR_EMAIL:-}"
RELEASE_NOTES=""
SKIP_BUILD=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./scripts/publish-altstore.sh --repo <owner/repo> --author "Full Name <email@example.com>" [options]

Required (via flags or env vars; no personal defaults):
  --repo <owner/repo>          GitHub repository hosting AltStore apps.json (env: ALTSTORE_REPO)
  --author "Name <email>"      Git commit author and AltStore developerName (env: ALTSTORE_AUTHOR)
                               Alternatively pass both --author-name and --author-email
                               (env: ALTSTORE_AUTHOR_NAME, ALTSTORE_AUTHOR_EMAIL)

Options:
  --notes "<text>"             Custom release notes
  --skip-build                 Reuse existing Desk-sideload.ipa
  --dry-run                    Validate IPA and print summary without publishing or pushing
  -h, --help                   Show this help text
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      if [[ $# -lt 2 ]]; then
        echo "[publish-altstore] --repo requires a value" >&2
        exit 2
      fi
      ALTSTORE_REPO="$2"
      shift 2
      ;;
    --author)
      if [[ $# -lt 2 ]]; then
        echo "[publish-altstore] --author requires a value (\"Full Name <email@example.com>\")" >&2
        exit 2
      fi
      ALTSTORE_AUTHOR="$2"
      shift 2
      ;;
    --author-name)
      if [[ $# -lt 2 ]]; then
        echo "[publish-altstore] --author-name requires a value" >&2
        exit 2
      fi
      ALTSTORE_AUTHOR_NAME="$2"
      shift 2
      ;;
    --author-email)
      if [[ $# -lt 2 ]]; then
        echo "[publish-altstore] --author-email requires a value" >&2
        exit 2
      fi
      ALTSTORE_AUTHOR_EMAIL="$2"
      shift 2
      ;;
    --notes)
      if [[ $# -lt 2 ]]; then
        echo "[publish-altstore] --notes requires a value" >&2
        exit 2
      fi
      RELEASE_NOTES="$2"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[publish-altstore] Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ -n "${ALTSTORE_AUTHOR}" ]]; then
  author_regex='^([^<>]+)[[:space:]]*<([^<>[:space:]]+@[^<>[:space:]]+)>$'
  if [[ "${ALTSTORE_AUTHOR}" =~ $author_regex ]]; then
    parsed_name="$(printf '%s' "${BASH_REMATCH[1]}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    parsed_email="${BASH_REMATCH[2]}"
    if [[ -z "${ALTSTORE_AUTHOR_NAME}" ]]; then
      ALTSTORE_AUTHOR_NAME="${parsed_name}"
    fi
    if [[ -z "${ALTSTORE_AUTHOR_EMAIL}" ]]; then
      ALTSTORE_AUTHOR_EMAIL="${parsed_email}"
    fi
  else
    echo "[publish-altstore] Invalid --author format. Expected \"Full Name <email@example.com>\"." >&2
    exit 2
  fi
fi

if [[ -z "${ALTSTORE_REPO}" || ! "${ALTSTORE_REPO}" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; then
  echo "[publish-altstore] Missing or invalid --repo <owner/repo> (or ALTSTORE_REPO env var)." >&2
  usage >&2
  exit 2
fi

if [[ -z "${ALTSTORE_AUTHOR_NAME}" || -z "${ALTSTORE_AUTHOR_EMAIL}" ]]; then
  echo "[publish-altstore] Missing --author \"Full Name <email@example.com>\" (or ALTSTORE_AUTHOR / ALTSTORE_AUTHOR_NAME + ALTSTORE_AUTHOR_EMAIL)." >&2
  usage >&2
  exit 2
fi

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
  "${ROOT_DIR}/scripts/build-ipa.sh"
fi

IPA_PATH="${ROOT_DIR}/Desk-sideload.ipa"
ICON_PATH="${ROOT_DIR}/DeskApp/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"

if [[ ! -f "${IPA_PATH}" ]]; then
  echo "[publish-altstore] Missing IPA at ${IPA_PATH}" >&2
  exit 1
fi
if [[ ! -f "${ICON_PATH}" ]]; then
  echo "[publish-altstore] Missing 1024x1024 AppIcon PNG at ${ICON_PATH}" >&2
  exit 1
fi

INSPECT_DIR="$(mktemp -d)"
trap 'rm -rf "${INSPECT_DIR}"' EXIT
unzip -q "${IPA_PATH}" -d "${INSPECT_DIR}"

APP_DIR="${INSPECT_DIR}/Payload/Desk.app"
PLIST_PATH="${APP_DIR}/Info.plist"
if [[ ! -f "${PLIST_PATH}" ]]; then
  echo "[publish-altstore] Info.plist missing inside IPA" >&2
  exit 1
fi

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${PLIST_PATH}")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${PLIST_PATH}")"
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :MinimumOSVersion' "${PLIST_PATH}")"

if ! /usr/libexec/PlistBuddy -c 'Print :CFBundleIcons:CFBundlePrimaryIcon:CFBundleIconFiles' "${PLIST_PATH}" >/dev/null 2>&1; then
  echo "[publish-altstore] Compiled CFBundleIcons missing in Info.plist" >&2
  exit 1
fi
if ! ls "${APP_DIR}"/AppIcon*.png >/dev/null 2>&1; then
  echo "[publish-altstore] Compiled AppIcon PNGs missing inside Desk.app" >&2
  exit 1
fi

if [[ -n "${DESK_FORBIDDEN_STRINGS_REGEX:-}" ]]; then
  # No `grep -q`: an early exit would SIGPIPE `strings` and, under pipefail, skip this gate.
  if strings "${APP_DIR}/Desk" | grep -iE -- "${DESK_FORBIDDEN_STRINGS_REGEX}" >/dev/null; then
    echo "[publish-altstore] Refusing to publish: forbidden private string detected in Desk binary" >&2
    exit 1
  fi
fi

IPA_SIZE="$(stat -f %z "${IPA_PATH}")"
TAG="desk-${VERSION}"
ASSET_IPA="Desk-${VERSION}.ipa"
ASSET_ICON="Desk-icon.png"
VERSION_DATE="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

if [[ -z "${RELEASE_NOTES}" ]]; then
  RELEASE_NOTES="Desk ${VERSION}: native SwiftUI iOS command surface for Desk v2 over Tailscale, with lean Spaces/Queue/Roadmap/Fleet navigation, live voice bridge, interactive ANSI terminal, and QR pairing. Unsigned; AltStore signs it on install."
fi

echo "[publish-altstore] Verified IPA:"
echo "  Bundle ID: ${BUNDLE_ID}"
echo "  Version:   ${VERSION} (min iOS ${MIN_OS})"
echo "  Size:      ${IPA_SIZE} bytes"
echo "  Repo:      ${ALTSTORE_REPO} (tag ${TAG})"
echo "  Author:    ${ALTSTORE_AUTHOR_NAME} <${ALTSTORE_AUTHOR_EMAIL}>"

if [[ "${DRY_RUN}" -eq 1 ]]; then
  echo "[publish-altstore] Dry run complete; no release or git push performed."
  exit 0
fi

STAGE_IPA="${INSPECT_DIR}/${ASSET_IPA}"
STAGE_ICON="${INSPECT_DIR}/${ASSET_ICON}"
cp "${IPA_PATH}" "${STAGE_IPA}"
cp "${ICON_PATH}" "${STAGE_ICON}"

if gh release view "${TAG}" -R "${ALTSTORE_REPO}" >/dev/null 2>&1; then
  gh release upload "${TAG}" "${STAGE_IPA}" "${STAGE_ICON}" --clobber -R "${ALTSTORE_REPO}"
  gh release edit "${TAG}" --title "Desk ${VERSION}" --notes "${RELEASE_NOTES}" -R "${ALTSTORE_REPO}"
else
  gh release create "${TAG}" "${STAGE_IPA}" "${STAGE_ICON}" \
    -R "${ALTSTORE_REPO}" \
    --title "Desk ${VERSION}" \
    --notes "${RELEASE_NOTES}" \
    --latest=false
fi

WORK_CLONE="${INSPECT_DIR}/altstore-repo"
gh repo clone "${ALTSTORE_REPO}" "${WORK_CLONE}" -- --depth 1

python3 - "${WORK_CLONE}/apps.json" "${BUNDLE_ID}" "${VERSION}" "${VERSION_DATE}" "${RELEASE_NOTES}" "${ALTSTORE_REPO}" "${TAG}" "${ASSET_IPA}" "${ASSET_ICON}" "${IPA_SIZE}" "${MIN_OS}" "${ALTSTORE_AUTHOR_NAME}" "${PLIST_PATH}" <<'PY'
import json
import plistlib
import sys
from pathlib import Path

apps_path = Path(sys.argv[1])
bundle_id, version, version_date, release_notes, repo, tag, asset_ipa, asset_icon, size_str, min_os, developer_name, plist_path = sys.argv[2:]
size = int(size_str)

data = json.loads(apps_path.read_text(encoding="utf-8"))
info = plistlib.loads(Path(plist_path).read_bytes())
entry = {
    "name": "Desk",
    "bundleIdentifier": bundle_id,
    "developerName": developer_name,
    "version": version,
    "versionDate": version_date,
    "versionDescription": release_notes,
    "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{asset_ipa}",
    "localizedDescription": "Desk: native iPhone command surface for Desk v2 over Tailscale. Monitor agent Spaces in real time, talk through live voice, run interactive terminal sessions, review artifacts, manage Linear Lanes, and approve decisions in one unified Queue.",
    "iconURL": f"https://github.com/{repo}/releases/download/{tag}/{asset_icon}",
    "tintColor": "F5A623",
    "size": size,
    "minOSVersion": min_os,
    # The stores compare this with the app and may refuse it when something is missing here.
    "appPermissions": {
        "entitlements": ["com.apple.security.application-groups"],
        "privacy": {key: text for key, text in info.items() if key.endswith("UsageDescription")},
    },
}

apps = data.get("apps", [])
replaced = False
for idx, existing in enumerate(apps):
    if existing.get("bundleIdentifier") == bundle_id:
        apps[idx] = entry
        replaced = True
        break
if not replaced:
    apps.append(entry)
data["apps"] = apps

apps_path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
PY

git -C "${WORK_CLONE}" config user.name "${ALTSTORE_AUTHOR_NAME}"
git -C "${WORK_CLONE}" config user.email "${ALTSTORE_AUTHOR_EMAIL}"
if git -C "${WORK_CLONE}" diff --quiet apps.json; then
  echo "[publish-altstore] apps.json unchanged."
else
  git -C "${WORK_CLONE}" add apps.json
  git -C "${WORK_CLONE}" commit -m "Publish Desk ${VERSION} to AltStore source"
  git -C "${WORK_CLONE}" push origin HEAD
fi

echo "[publish-altstore] Published Desk ${VERSION} to https://github.com/${ALTSTORE_REPO}/releases/tag/${TAG}"
