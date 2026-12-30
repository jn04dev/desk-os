#!/usr/bin/env bash
set -euo pipefail

# Checks a signed Desk.app with its backend before a release (JND-207): processor types, checksums, signatures,
# entitlements and licence notices. Changes nothing. Ends with an error and every problem it found.
#
# Usage: verify-bundle.sh [--developer-id] [--notarized] <Desk.app>
#   --developer-id   also demand a Developer ID signature of one team, with Apple's time stamp
#   --notarized      also demand Apple's notarization ticket in the app and Gatekeeper's yes

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NEEDS_DEVELOPER_ID=0
NEEDS_TICKET=0
APP=""
for argument in "$@"; do
  case "${argument}" in
    --developer-id) NEEDS_DEVELOPER_ID=1 ;;
    --notarized) NEEDS_DEVELOPER_ID=1; NEEDS_TICKET=1 ;;
    -*) echo "[verify] ERROR: unknown option ${argument}" >&2; exit 2 ;;
    *) APP="${argument}" ;;
  esac
done
if [[ ! -d "${APP}/Contents" ]]; then
  echo "[verify] ERROR: usage: verify-bundle.sh [--developer-id] [--notarized] <Desk.app>" >&2
  exit 2
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/desk-verify.XXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT
PROBLEMS=0
problem() { echo "[verify] PROBLEM: $*" >&2; PROBLEMS=$((PROBLEMS + 1)); }

CONTENTS="${APP}/Contents"
DESK="${CONTENTS}/MacOS/Desk"
NODE="${CONTENTS}/Helpers/node"
HERDR="${CONTENTS}/Helpers/herdr"
pin() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])' "${ROOT_DIR}/Config/backend-pins.json" "$1" "$2"; }

# --- Files, checksums, licences ---------------------------------------------------------------------------------------

python3 - "${CONTENTS}" "${ROOT_DIR}/Config/backend-pins.json" <<'PY' || PROBLEMS=$((PROBLEMS + 1))
import hashlib
import json
import pathlib
import re
import sys

contents = pathlib.Path(sys.argv[1])
pins = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
problems = []

try:
    manifest = json.loads((contents / "Resources/backend-manifest.json").read_text(encoding="utf-8"))
    listed = {file["path"]: file for file in manifest["files"]}
    build, packages = manifest["build"], manifest["packages"]
except (OSError, ValueError, KeyError, TypeError) as error:
    sys.exit(f"[verify] PROBLEM: no usable Resources/backend-manifest.json: {error!r}")

if manifest.get("schema") != 1:
    problems.append(f"the manifest has schema {manifest.get('schema')!r}")
if len(listed) != len(manifest["files"]):
    problems.append("the manifest names a file twice")
if manifest.get("nodeVersion") != pins["node"]["version"]:
    problems.append(f"Node {manifest.get('nodeVersion')} is not the pinned {pins['node']['version']}")
if manifest.get("herdrVersion") != pins["herdr"]["version"]:
    problems.append(f"Herdr {manifest.get('herdrVersion')} is not the pinned {pins['herdr']['version']}")
if manifest.get("serverCommit") != pins["server"]["commit"]:
    problems.append(f"Desk Server {manifest.get('serverCommit')} is not the pinned {pins['server']['commit']}")

LICENSES = "Resources/backend-licenses"
expected = {
    "Helpers/node": "helper",
    "Helpers/herdr": "helper",
    "Resources/desk-server/server.mjs": "data",
    f"{LICENSES}/node.txt": "data",
    f"{LICENSES}/herdr.txt": "data",
    f"{LICENSES}/desk-server.txt": "data",
    f"{LICENSES}/packages.txt": "data",
}
if {path: file.get("kind") for path, file in listed.items()} != expected:
    problems.append(f"the manifest lists {sorted(listed)}, not {sorted(expected)}")

for folder in ("Helpers", "Resources/desk-server", LICENSES):
    for file in (contents / folder).rglob("*"):
        if file.is_symlink() or not file.is_file():
            problems.append(f"{file.relative_to(contents)} is not a plain file")
        elif str(file.relative_to(contents)) not in listed:
            problems.append(f"{file.relative_to(contents)} is not in the manifest")

for path, file in listed.items():
    try:
        found = hashlib.sha256((contents / path).read_bytes()).hexdigest()
    except OSError:
        problems.append(f"{path} is missing")
        continue
    if found != file.get("sha256"):
        problems.append(f"{path} does not have the checksum in the manifest")

server = listed.get("Resources/desk-server/server.mjs", {}).get("sha256", "")
wanted_build = f"{pins['server']['commit'][:12]}-{server[:8]}-node{pins['node']['version']}-herdr{pins['herdr']['version']}"
if build != wanted_build:
    problems.append(f"the build is named {build}, not {wanted_build}")


def text(name):
    try:
        return (contents / LICENSES / name).read_text(encoding="utf-8")
    except (OSError, ValueError):
        return ""


if "Node.js is licensed for use as follows" not in text("node.txt"):
    problems.append("the licence of Node is missing")
# The same bytes as in the repository, where a test checks what is in them.
herdr_license = pathlib.Path(sys.argv[2]).parent / "licenses/herdr.txt"
if text("herdr.txt") != herdr_license.read_text(encoding="utf-8") or "Apache License" not in text("herdr.txt"):
    problems.append("the licence of Herdr is missing")
if "Copyright" not in text("desk-server.txt"):
    problems.append("the licence of Desk Server is missing")
if not packages:
    problems.append("the manifest names no packages")
sections = dict(re.findall(r"^-{72}\n(\S+ \S+) \([^\n]*\)\n-{72}\n(.*?)(?=^-{72}$|\Z)", text("packages.txt"), re.S | re.M))
for package in packages:
    if len(sections.get(package, "").strip()) < 200:
        problems.append(f"the licence of {package} is missing")

for problem in problems:
    print(f"[verify] PROBLEM: {problem}", file=sys.stderr)
sys.exit(1 if problems else 0)
PY

# --- Processor types --------------------------------------------------------------------------------------------------

archs() { lipo -archs "$1" 2>/dev/null | tr ' ' '\n' | sort | xargs; }
for helper in "${NODE}" "${HERDR}"; do
  name="Helpers/$(basename "${helper}")"
  [[ "$(archs "${helper}")" == "arm64" ]] || problem "${name} is for '$(archs "${helper}")', not only for arm64"
  [[ -x "${helper}" ]] || problem "${name} is not executable"
done
[[ "$(archs "${DESK}")" == "arm64 x86_64" ]] || problem "Desk is for '$(archs "${DESK}")', not for arm64 and x86_64"

# --- Signatures and entitlements --------------------------------------------------------------------------------------

codesign --verify --deep --strict "${APP}" 2>"${WORK_DIR}/verify.txt" || problem "the signature is not valid: $(tr '\n' ' ' <"${WORK_DIR}/verify.txt")"

entitlements() { # <program or app> <file>
  codesign --display --entitlements - --xml "$1" >"$2" 2>/dev/null || true
}
entitlements "${NODE}" "${WORK_DIR}/node.plist"
entitlements "${HERDR}" "${WORK_DIR}/herdr.plist"
entitlements "${APP}" "${WORK_DIR}/app.plist"
python3 - "${WORK_DIR}/node.plist" "${WORK_DIR}/herdr.plist" "${WORK_DIR}/app.plist" <<'PY' || PROBLEMS=$((PROBLEMS + 1))
import pathlib
import plistlib
import sys


def read(path):
    data = pathlib.Path(path).read_bytes()
    return plistlib.loads(data) if data.strip() else {}


node, herdr, app = map(read, sys.argv[1:])
ok = True
if node != {"com.apple.security.cs.allow-jit": True}:
    print(f"[verify] PROBLEM: Node may have only allow-jit, but it has {node}", file=sys.stderr)
    ok = False
if herdr:
    print(f"[verify] PROBLEM: Herdr may have no entitlements, but it has {herdr}", file=sys.stderr)
    ok = False
# Desk itself needs no exception from the Hardened Runtime, and a release must not be open to debuggers.
extra = [key for key in app if key.startswith("com.apple.security.cs.") or key.endswith("get-task-allow")]
if extra:
    print(f"[verify] PROBLEM: Desk has the entitlements {extra}", file=sys.stderr)
    ok = False
sys.exit(0 if ok else 1)
PY

for item in "${NODE}" "${HERDR}" "${APP}"; do
  name="$(basename "${item}")"
  codesign --display --verbose=4 "${item}" 2>"${WORK_DIR}/${name}.txt" || true
  grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\(([a-z,-]+,)?runtime' "${WORK_DIR}/${name}.txt" || problem "${name} has no Hardened Runtime"
  if [[ "${NEEDS_DEVELOPER_ID}" == 1 ]]; then
    # The certificate of a Developer ID Application, issued by Apple.
    codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "${item}" 2>/dev/null \
      || problem "${name} is not signed with a Developer ID"
    grep -q '^Timestamp=' "${WORK_DIR}/${name}.txt" || problem "${name} has no time stamp from Apple"
  fi
done
# "TeamIdentifier=not set" and no "Authority" for ad-hoc signatures.
signer() { grep -E '^(TeamIdentifier|Authority)=' "${WORK_DIR}/$1.txt" || true; }
for helper in node herdr; do
  [[ "$(signer "${helper}")" == "$(signer "$(basename "${APP}")")" ]] || problem "${helper} and Desk have different signers"
done

if [[ "${NEEDS_TICKET}" == 1 ]]; then
  xcrun stapler validate "${APP}" >/dev/null 2>&1 || problem "the app has no notarization ticket"
  spctl --assess --type execute "${APP}" 2>/dev/null || problem "Gatekeeper refuses the app"
fi

# --- Does it run ------------------------------------------------------------------------------------------------------

if [[ "${PROBLEMS}" == 0 && "$(uname -m)" == "arm64" ]]; then
  wanted="v$(pin node version)"
  # Starts the just-in-time compiler too, which is what the entitlement is for.
  found="$("${NODE}" -p 'let sum = 0; for (let i = 0; i < 3e6; i++) sum += i % 7; sum > 0 ? process.version : ""' 2>/dev/null || true)"
  [[ "${found}" == "${wanted}" ]] || problem "Node does not run as ${wanted}: '${found}'"
  wanted="herdr $(pin herdr version)"
  # In an empty home folder, so that it neither reads nor writes the settings of the person who builds.
  found="$(env -i HOME="${WORK_DIR}" PATH=/usr/bin:/bin "${HERDR}" --version 2>/dev/null | head -n 1 || true)"
  [[ "${found}" == "${wanted}" ]] || problem "Herdr does not run as ${wanted}: '${found}'"
fi

if [[ "${PROBLEMS}" != 0 ]]; then
  echo "[verify] ${APP} is NOT ready for a release" >&2
  exit 1
fi
echo "[verify] ${APP} is good: arm64 helpers, checksums, signatures, entitlements and licences"
