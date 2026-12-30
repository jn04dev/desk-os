#!/usr/bin/env bash
set -euo pipefail

# Tests build-mac-app.sh, embed-backend.sh and verify-bundle.sh without Xcode and without a certificate (JND-207):
# a tiny Universal app stands in for Desk, and small programs stand in for Apple's notary service.
#
# Usage: test-bundle.sh [folder for the finished app]
# Needs Apple silicon, Apple's Command Line Tools, Node 24 or newer and pnpm. DESK_SERVER_SOURCE and DESK_BACKEND_CACHE work as in
# embed-backend.sh.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/desk-bundle-test.XXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
KEEP_IN="${1:-}"
# The caller may be set up for a real release.
unset CODESIGN_IDENTITY DESK_MAC_SIGN_IDENTITY NOTARY_PROFILE DESK_MAC_USE_XCODE_SIGNING DESK_MAC_EMBED_BACKEND
BAD=0
RAN=0
pass() { RAN=$((RAN + 1)); echo "pass $1"; }
miss() { RAN=$((RAN + 1)); BAD=$((BAD + 1)); echo "FAIL $1"; [[ -z "${2:-}" ]] || sed 's/^/     /' "$2" | tail -20; }
expect_ok() { # <name> <command...>
  local name="$1"; shift
  if "$@" >"${WORK_DIR}/log" 2>&1; then pass "${name}"; else miss "${name}" "${WORK_DIR}/log"; fi
}
expect_problem() { # <name> <text> <command...>: it must fail, and for that reason
  local name="$1" text="$2"; shift 2
  if "$@" >"${WORK_DIR}/log" 2>&1; then miss "${name}: it passed" "${WORK_DIR}/log"
  elif grep -qF -- "${text}" "${WORK_DIR}/log"; then pass "${name}"
  else miss "${name}: another reason" "${WORK_DIR}/log"; fi
}

# --- An app to work with ----------------------------------------------------------------------------------------------

PLAIN="${WORK_DIR}/plain/Desk.app"
mkdir -p "${PLAIN}/Contents/MacOS" "${PLAIN}/Contents/Resources"
printf 'int main(void) { return 0; }\n' >"${WORK_DIR}/main.c"
clang -arch arm64 -arch x86_64 -mmacosx-version-min=15.0 -o "${PLAIN}/Contents/MacOS/Desk" "${WORK_DIR}/main.c"
python3 - "${PLAIN}/Contents/Info.plist" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "wb") as file:
    plistlib.dump({
        "CFBundleIdentifier": "dev.jn04.desk.mac", "CFBundleExecutable": "Desk", "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "9.9.9", "CFBundleVersion": "999", "LSMinimumSystemVersion": "15.0",
    }, file)
PY

build() { # <out folder>, the rest of the choices come from the environment
  DESK_MAC_PREBUILT_APP="${PLAIN}" DESK_MAC_OUT_DIR="$1" DESK_MAC_DERIVED_DATA="${WORK_DIR}/derived" "${ROOT_DIR}/scripts/build-mac-app.sh"
}
verify() { "${ROOT_DIR}/scripts/verify-bundle.sh" "$@"; }

OUT="${WORK_DIR}/out"
expect_ok "an ad-hoc build" build "${OUT}"
[[ -d "${OUT}/Desk.app/Contents/Helpers" ]] || { echo "nothing to test without a build"; exit 1; }
APP="${OUT}/Desk.app"
expect_ok "the finished app is good" verify "${APP}"
mkdir "${WORK_DIR}/unzipped"
ditto -x -k "${OUT}/Desk-macOS-universal.zip" "${WORK_DIR}/unzipped"
expect_ok "so is the one in the archive" verify "${WORK_DIR}/unzipped/Desk.app"
if [[ -f "${OUT}/Desk-macOS-universal.dmg" ]]; then pass "there is a disk image"; else miss "there is a disk image"; fi
expect_problem "an ad-hoc app is not a Developer ID app" "is not signed with a Developer ID" verify --developer-id "${APP}"

FIRST="$(shasum -a 256 "${APP}/Contents/Resources/desk-server/server.mjs")"
CODESIGN_IDENTITY=- "${ROOT_DIR}/scripts/embed-backend.sh" "${WORK_DIR}/unzipped/Desk.app" >/dev/null
SECOND="$(shasum -a 256 "${WORK_DIR}/unzipped/Desk.app/Contents/Resources/desk-server/server.mjs")"
if [[ "${FIRST%% *}" == "${SECOND%% *}" ]]; then pass "the same commit gives the same server"; else miss "the same commit gives the same server"; fi

expect_ok "a build without the backend" env DESK_MAC_EMBED_BACKEND=0 DESK_MAC_PREBUILT_APP="${PLAIN}" DESK_MAC_OUT_DIR="${WORK_DIR}/without" \
  DESK_MAC_DERIVED_DATA="${WORK_DIR}/derived" "${ROOT_DIR}/scripts/build-mac-app.sh"
if [[ ! -e "${WORK_DIR}/without/Desk.app/Contents/Helpers" ]]; then pass "it has no helpers"; else miss "it has no helpers"; fi

# --- What verify-bundle.sh must refuse --------------------------------------------------------------------------------

COPY="${WORK_DIR}/copy/Desk.app"
HELPER="${COPY}/Contents/Helpers/node"
HERDR="${COPY}/Contents/Helpers/herdr"
RESOURCES="${COPY}/Contents/Resources"
fresh() { rm -rf "${WORK_DIR:?}/copy"; mkdir "${WORK_DIR}/copy"; ditto "${APP}" "${COPY}"; }
# Makes manifest and signatures fit again, so that only the change under test is left to find.
reseal() {
  python3 - "${COPY}/Contents" <<'PY'
import hashlib
import json
import pathlib
import sys

contents = pathlib.Path(sys.argv[1])
path = contents / "Resources/backend-manifest.json"
manifest = json.loads(path.read_text())
for file in manifest["files"]:
    if (contents / file["path"]).is_file():
        file["sha256"] = hashlib.sha256((contents / file["path"]).read_bytes()).hexdigest()
path.write_text(json.dumps(manifest))
PY
  codesign --force --options runtime --sign - --entitlements "${ROOT_DIR}/DeskMacApp/DeskMac.entitlements" "${COPY}" 2>/dev/null
}
sign_node() { # <extra entitlement or nothing>
  python3 - "${WORK_DIR}/node.plist" "$@" <<'PY'
import plistlib
import sys

keys = ["com.apple.security.cs.allow-jit", *sys.argv[2:]]
with open(sys.argv[1], "wb") as file:
    plistlib.dump({key: True for key in keys}, file)
PY
  codesign --force --options runtime --identifier dev.jn04.desk.node --sign - --entitlements "${WORK_DIR}/node.plist" "${HELPER}" 2>/dev/null
}
sign_herdr() { codesign --force --options runtime --identifier dev.jn04.desk.herdr --sign - "$@" "${HERDR}" 2>/dev/null; }

fresh; sign_node; sign_herdr; reseal
expect_ok "a copy that is only signed again" verify "${COPY}"
fresh; printf 'x' >>"${RESOURCES}/desk-server/server.mjs"
expect_problem "a changed server" "server.mjs does not have the checksum" verify "${COPY}"
fresh; rm "${RESOURCES}/backend-licenses/node.txt"; reseal
expect_problem "no licence of Node" "the licence of Node is missing" verify "${COPY}"
fresh; head -n 60 "${ROOT_DIR}/Config/licenses/herdr.txt" >"${RESOURCES}/backend-licenses/herdr.txt"; reseal
expect_problem "only the start of the licences of Herdr" "the licence of Herdr is missing" verify "${COPY}"
fresh; rm "${HERDR}"; reseal
expect_problem "no Herdr" "Helpers/herdr is missing" verify "${COPY}"
fresh; python3 -c 'import pathlib, sys; p = pathlib.Path(sys.argv[1]); p.write_text(p.read_text().split("\n" + "-" * 72)[0])' "${RESOURCES}/backend-licenses/packages.txt"; reseal
expect_problem "no licences of the packages" "the licence of ws" verify "${COPY}"
fresh; printf 'x' >"${COPY}/Contents/Helpers/extra"; codesign --force --sign - "${COPY}/Contents/Helpers/extra" 2>/dev/null; reseal
expect_problem "a helper that is not listed" "Helpers/extra is not in the manifest" verify "${COPY}"
fresh; rm "${RESOURCES}/backend-manifest.json"
expect_problem "no manifest" "no usable Resources/backend-manifest.json" verify "${COPY}"
for arch in "x86_64" "arm64 -arch x86_64"; do
  # shellcheck disable=SC2086
  fresh; clang -arch ${arch} -o "${HELPER}" "${WORK_DIR}/main.c"; sign_node; reseal
  expect_problem "a helper for ${arch/ -arch / and }" "Helpers/node is for" verify "${COPY}"
  # shellcheck disable=SC2086
  fresh; clang -arch ${arch} -o "${HERDR}" "${WORK_DIR}/main.c"; sign_herdr; reseal
  expect_problem "Herdr for ${arch/ -arch / and }" "Helpers/herdr is for" verify "${COPY}"
done
fresh; clang -arch arm64 -o "${HERDR}" "${WORK_DIR}/main.c"; sign_herdr; reseal
expect_problem "another program in the place of Herdr" "Herdr does not run as" verify "${COPY}"
for key in com.apple.security.cs.allow-dyld-environment-variables com.apple.security.cs.disable-library-validation \
  com.apple.security.cs.allow-unsigned-executable-memory com.apple.security.get-task-allow; do
  fresh; sign_node "${key}"; reseal
  expect_problem "Node with ${key##*.}" "Node may have only allow-jit" verify "${COPY}"
done
fresh; codesign --force --identifier dev.jn04.desk.node --sign - --entitlements "${ROOT_DIR}/Config/NodeHelper.entitlements" "${HELPER}" 2>/dev/null; reseal
expect_problem "Node without the Hardened Runtime" "node has no Hardened Runtime" verify "${COPY}"
fresh; sign_herdr --entitlements "${ROOT_DIR}/Config/NodeHelper.entitlements"; reseal
expect_problem "Herdr with the entitlement of Node" "Herdr may have no entitlements" verify "${COPY}"
fresh; codesign --force --identifier dev.jn04.desk.herdr --sign - "${HERDR}" 2>/dev/null; reseal
expect_problem "Herdr without the Hardened Runtime" "herdr has no Hardened Runtime" verify "${COPY}"

# --- The path with a certificate --------------------------------------------------------------------------------------

expect_problem "a notary profile without a certificate" "NOTARY_PROFILE needs a Developer ID" env NOTARY_PROFILE=test "${ROOT_DIR}/scripts/build-mac-app.sh"

STANDINS="${WORK_DIR}/bin"
export CALLS="${WORK_DIR}/calls"
mkdir "${STANDINS}"
# Signs ad-hoc in place of the certificate, and says that what it signed that way is a Developer ID with a time stamp.
cat >"${STANDINS}/codesign" <<'SH'
#!/bin/bash
echo "codesign $*" >>"${CALLS}"
arguments=()
for argument in "$@"; do
  case "${argument}" in
    "Developer ID Application: Test (TEAM123456)") arguments+=("-") ;;
    --timestamp) ;;
    -R=*) exit 0 ;;
    *) arguments+=("${argument}") ;;
  esac
done
/usr/bin/codesign "${arguments[@]}" || exit
if [[ "$*" == *--verbose=4* ]]; then echo "Timestamp=today" >&2; fi
SH
cat >"${STANDINS}/xcrun" <<'SH'
#!/bin/bash
echo "xcrun $*" >>"${CALLS}"
if [[ "$1 $2" == "notarytool submit" ]]; then echo "{\"id\": \"id-1\", \"status\": \"${NOTARY_ANSWER:-Accepted}\"}"; fi
if [[ "$1 $2" == "notarytool log" ]]; then echo "the reason from Apple"; fi
SH
cat >"${STANDINS}/spctl" <<'SH'
#!/bin/bash
echo "spctl $*" >>"${CALLS}"
SH
chmod +x "${STANDINS}/"*
signed_build() { # <out folder> <answer of the notary>
  env PATH="${STANDINS}:${PATH}" CODESIGN_IDENTITY="Developer ID Application: Test (TEAM123456)" NOTARY_PROFILE=test-profile NOTARY_ANSWER="$2" \
    DESK_MAC_PREBUILT_APP="${PLAIN}" DESK_MAC_OUT_DIR="$1" DESK_MAC_DERIVED_DATA="${WORK_DIR}/derived" "${ROOT_DIR}/scripts/build-mac-app.sh"
}
: >"${CALLS}"
expect_ok "a build with a certificate and the notary" signed_build "${WORK_DIR}/signed" Accepted
# Each step as one word, in the order it must have. The signatures for the staple must exist before the upload.
steps="$(sed -nE \
  -e 's/^codesign .*--timestamp.*Helpers\/node$/sign-node/p' \
  -e 's/^codesign .*--timestamp.*Helpers\/herdr$/sign-herdr/p' \
  -e 's/^codesign .*--timestamp.*DeskMac.entitlements .*Desk.app$/sign-app/p' \
  -e 's/^codesign .*--timestamp.*\.dmg$/sign-image/p' \
  -e 's/^xcrun notarytool submit .*\.zip --keychain-profile test-profile --wait.*/send-app/p' \
  -e 's/^xcrun notarytool submit .*\.dmg --keychain-profile test-profile --wait.*/send-image/p' \
  -e 's/^xcrun stapler staple .*Desk.app$/staple-app/p' \
  -e 's/^xcrun stapler staple .*\.dmg$/staple-image/p' \
  -e 's/^spctl --assess .*Desk.app$/ask-gatekeeper/p' "${CALLS}" | xargs)"
wanted="sign-node sign-herdr sign-app send-app staple-app ask-gatekeeper sign-image send-image staple-image"
if [[ "${steps}" == "${wanted}" ]]; then pass "every step in its order"; else miss "the steps were: ${steps}"; fi
if [[ ! -e "${WORK_DIR}/signed/notary-upload.zip" && ! -e "${WORK_DIR}/signed/notary-answer.json" ]]; then pass "no leftovers"; else miss "no leftovers"; fi
expect_problem "a build that Apple refuses" "the reason from Apple" signed_build "${WORK_DIR}/refused" Invalid
if [[ ! -e "${WORK_DIR}/refused/Desk-macOS-universal.zip" ]]; then pass "it leaves no archive to publish"; else miss "it leaves no archive to publish"; fi

if [[ -n "${KEEP_IN}" ]]; then mkdir -p "${KEEP_IN}"; rm -rf "${KEEP_IN:?}/Desk.app"; ditto "${APP}" "${KEEP_IN}/Desk.app"; fi
echo "BUNDLE ran=${RAN} bad=${BAD}"
[[ "${BAD}" == 0 ]]
