#!/usr/bin/env bash
set -euo pipefail

# Puts Desk Server and the Node that runs it into a Desk.app (JND-207):
#
#   Contents/Helpers/node                       Node for Apple silicon, signed with Config/NodeHelper.entitlements
#   Contents/Resources/desk-server/server.mjs   Desk Server in one file
#   Contents/Resources/backend-licenses/        the licences of Node, Desk Server and its packages
#   Contents/Resources/backend-manifest.json    the list of these files with their checksums
#
# Usage: embed-backend.sh <Desk.app>
#   CODESIGN_IDENTITY    who signs Node; ad-hoc ("-") when not set
#   DESK_SERVER_SOURCE   a local desk-server repository to take the pinned commit from instead of GitHub
#   DESK_BACKEND_CACHE   where downloads stay between builds
#
# Which Node and which Desk Server is decided only by Config/backend-pins.json. Needs Node 24 or newer and pnpm.
# Sign the app after this, never before: these files are part of what its signature covers.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PINS="${ROOT_DIR}/Config/backend-pins.json"
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
CACHE_DIR="${DESK_BACKEND_CACHE:-${ROOT_DIR}/DerivedData/backend}"

fail() { echo "[backend] ERROR: $*" >&2; exit 1; }
pin() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))[sys.argv[2]][sys.argv[3]])' "${PINS}" "$1" "$2"; }

[[ $# -eq 1 && -f "$1/Contents/Info.plist" ]] || fail "usage: embed-backend.sh <Desk.app>"
CONTENTS="$(cd "$1/Contents" && pwd)"

NODE_VERSION="$(pin node version)"
NODE_URL="$(pin node url)"
NODE_SHA256="$(pin node sha256)"
SERVER_REPOSITORY="$(pin server repository)"
SERVER_COMMIT="$(pin server commit)"
[[ "${SERVER_COMMIT}" =~ ^[0-9a-f]{40}$ ]] || fail "the pinned desk-server commit is not a full commit ID"

mkdir -p "${CACHE_DIR}"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/desk-backend.XXXXXX")"
trap 'rm -rf "${WORK_DIR:?}"' EXIT

# --- Node -------------------------------------------------------------------------------------------------------------

NODE_NAME="node-v${NODE_VERSION}-darwin-arm64"
NODE_ARCHIVE="${CACHE_DIR}/${NODE_NAME}.tar.gz"
matches_pin() { [[ -f "$1" && "$(shasum -a 256 "$1" | cut -d ' ' -f 1)" == "${NODE_SHA256}" ]]; }
if ! matches_pin "${NODE_ARCHIVE}"; then
  echo "[backend] Downloading Node ${NODE_VERSION} for Apple silicon..."
  curl --fail --silent --show-error --location --proto '=https' --retry 3 --output "${WORK_DIR}/node.tar.gz" "${NODE_URL}"
  matches_pin "${WORK_DIR}/node.tar.gz" || fail "the downloaded Node does not have the pinned checksum"
  mv "${WORK_DIR}/node.tar.gz" "${NODE_ARCHIVE}"
fi
mkdir "${WORK_DIR}/node"
tar -xzf "${NODE_ARCHIVE}" -C "${WORK_DIR}/node" --strip-components 1 "${NODE_NAME}/bin/node" "${NODE_NAME}/LICENSE"

# --- Desk Server ------------------------------------------------------------------------------------------------------

echo "[backend] Building Desk Server ${SERVER_COMMIT:0:12}..."
SOURCE="${DESK_SERVER_SOURCE:-${CACHE_DIR}/desk-server.git}"
if [[ -z "${DESK_SERVER_SOURCE:-}" ]]; then
  [[ -d "${SOURCE}" ]] || git init --quiet --bare "${SOURCE}"
  git -C "${SOURCE}" cat-file -e "${SERVER_COMMIT}^{commit}" 2>/dev/null \
    || git -C "${SOURCE}" fetch --quiet --depth 1 "${SERVER_REPOSITORY}" "${SERVER_COMMIT}"
fi
mkdir "${WORK_DIR}/server" "${WORK_DIR}/out"
# From the commit, so that nothing that is only in a working folder gets into the app.
git -C "${SOURCE}" archive "${SERVER_COMMIT}" | tar -xf - -C "${WORK_DIR}/server"
(
  cd "${WORK_DIR}/server"
  # No package may run a script of its own here.
  CI=1 pnpm install --frozen-lockfile --ignore-scripts --reporter=silent
  pnpm build >/dev/null
)
node "${ROOT_DIR}/scripts/bundle-desk-server.mjs" "${WORK_DIR}/server" "${WORK_DIR}/out"

# --- Into the app -----------------------------------------------------------------------------------------------------

LICENSES="${CONTENTS}/Resources/backend-licenses"
rm -rf "${CONTENTS:?}/Helpers" "${CONTENTS:?}/Resources/desk-server" "${LICENSES}" "${CONTENTS:?}/Resources/backend-manifest.json"
mkdir -p "${CONTENTS}/Helpers" "${CONTENTS}/Resources/desk-server" "${LICENSES}"
install -m 0755 "${WORK_DIR}/node/bin/node" "${CONTENTS}/Helpers/node"
install -m 0644 "${WORK_DIR}/out/server.mjs" "${CONTENTS}/Resources/desk-server/server.mjs"
install -m 0644 "${WORK_DIR}/node/LICENSE" "${LICENSES}/node.txt"
install -m 0644 "${WORK_DIR}/out/licenses/desk-server.txt" "${WORK_DIR}/out/licenses/packages.txt" "${LICENSES}/"

echo "[backend] Signing Node (${SIGN_IDENTITY})..."
SIGN_ARGS=(--force --options runtime --identifier dev.jn04.desk.node --entitlements "${ROOT_DIR}/Config/NodeHelper.entitlements")
[[ "${SIGN_IDENTITY}" == "-" ]] || SIGN_ARGS+=(--timestamp)
codesign "${SIGN_ARGS[@]}" --sign "${SIGN_IDENTITY}" "${CONTENTS}/Helpers/node"

# After the signature, which changes the file.
python3 - "${CONTENTS}" "${NODE_VERSION}" "${SERVER_COMMIT}" "${WORK_DIR}/out/packages.json" <<'PY'
import hashlib
import json
import pathlib
import sys

contents = pathlib.Path(sys.argv[1])
node_version, commit = sys.argv[2:4]
packages = json.loads(pathlib.Path(sys.argv[4]).read_text(encoding="utf-8"))


def entry(path, kind):
    return {"path": path, "kind": kind, "sha256": hashlib.sha256((contents / path).read_bytes()).hexdigest()}


server = entry("Resources/desk-server/server.mjs", "data")
licenses = sorted((contents / "Resources/backend-licenses").iterdir())
manifest = {
    "schema": 1,
    # The server's own checksum too: the same commit can be packed in another way.
    "build": f"{commit[:12]}-{server['sha256'][:8]}-node{node_version}",
    "nodeVersion": node_version,
    "serverCommit": commit,
    "packages": packages,
    "files": [entry("Helpers/node", "helper"), server]
    + [entry(str(file.relative_to(contents)), "data") for file in licenses],
}
(contents / "Resources/backend-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
print(f"[backend] Embedded {manifest['build']}")
PY
