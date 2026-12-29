#!/usr/bin/env bash
set -euo pipefail

# Atomically stages and Ed25519-signs a built Universal macOS release (`Desk-macOS-universal.zip`
# + `latest.json`) from `build/mac-dist/` (or `DESK_MAC_OUT_DIR`) into `~/.desk-v2/releases/mac/` (0700) so Desk v2
# serves authenticated, cryptographically verified in-app updates without ever exposing a half-written
# zip or manifest.
#
# Release notes, first match wins: `--notes` or `--notes-file`, the notes already in the built manifest
# (DESK_MAC_RELEASE_NOTES at build time), the section of the built version in CHANGELOG.md.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="${DESK_MAC_OUT_DIR:-${ROOT_DIR}/build/mac-dist}"
DEST_DIR="${DESK_MAC_STAGE_DIR:-${HOME}/.desk-v2/releases/mac}"
SIGNING_KEY="${DESK_MAC_SIGNING_KEY:-${HOME}/.desk-v2/keys/mac-update-ed25519.key}"
EXPECTED_BUNDLE_ID="${DESK_MAC_BUNDLE_ID:-dev.jn04.desk.mac}"
NOTES_OVERRIDE=""
HAS_NOTES_OVERRIDE="0"
NOTES_FILE=""
CHANGELOG_NOTES=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --notes)
      if [[ $# -lt 2 ]]; then
        echo "[stage-mac] ERROR: --notes requires a value" >&2
        exit 1
      fi
      NOTES_OVERRIDE="$2"
      HAS_NOTES_OVERRIDE="1"
      shift 2
      ;;
    --notes-file)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "[stage-mac] ERROR: --notes-file requires a value" >&2
        exit 1
      fi
      NOTES_FILE="$2"
      shift 2
      ;;
    --src-dir)
      if [[ $# -lt 2 ]]; then
        echo "[stage-mac] ERROR: --src-dir requires a value" >&2
        exit 1
      fi
      SRC_DIR="$2"
      shift 2
      ;;
    --dest-dir)
      if [[ $# -lt 2 ]]; then
        echo "[stage-mac] ERROR: --dest-dir requires a value" >&2
        exit 1
      fi
      DEST_DIR="$2"
      shift 2
      ;;
    --signing-key)
      if [[ $# -lt 2 ]]; then
        echo "[stage-mac] ERROR: --signing-key requires a value" >&2
        exit 1
      fi
      SIGNING_KEY="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: $0 [--notes \"Release notes...\" | --notes-file <path>] [--src-dir <dir>] [--dest-dir <dir>] [--signing-key <ed25519-pem>]"
      exit 0
      ;;
    *)
      echo "[stage-mac] ERROR: Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -n "${NOTES_FILE}" && "${HAS_NOTES_OVERRIDE}" == "1" ]]; then
  echo "[stage-mac] ERROR: Use either --notes or --notes-file, not both" >&2
  exit 1
fi

if [[ -z "${DEST_DIR}" || "${DEST_DIR}" == "/" || "${DEST_DIR}" == "${HOME}" ]]; then
  echo "[stage-mac] ERROR: Unsafe DEST_DIR: '${DEST_DIR}'" >&2
  exit 1
fi

SRC_ZIP="${SRC_DIR}/Desk-macOS-universal.zip"
SRC_MANIFEST="${SRC_DIR}/latest.json"

if [[ ! -f "${SRC_ZIP}" ]]; then
  echo "[stage-mac] ERROR: Missing source archive at ${SRC_ZIP}. Run ./scripts/build-mac-app.sh first." >&2
  exit 1
fi
if [[ ! -f "${SRC_MANIFEST}" ]]; then
  echo "[stage-mac] ERROR: Missing source manifest at ${SRC_MANIFEST}. Run ./scripts/build-mac-app.sh first." >&2
  exit 1
fi
if [[ ! -f "${SIGNING_KEY}" || -L "${SIGNING_KEY}" ]]; then
  echo "[stage-mac] ERROR: Missing or symlinked Ed25519 signing key at ${SIGNING_KEY}." >&2
  echo "[stage-mac] Generate one outside the repo: mkdir -p ~/.desk-v2/keys && chmod 0700 ~/.desk-v2/keys && openssl genpkey -algorithm ED25519 -out ~/.desk-v2/keys/mac-update-ed25519.key && chmod 0600 ~/.desk-v2/keys/mac-update-ed25519.key" >&2
  exit 1
fi

if [[ "${HAS_NOTES_OVERRIDE}" == "0" ]]; then
  VERSION="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("version") or "")' "${SRC_MANIFEST}")"
  if [[ -n "${NOTES_FILE}" ]]; then
    # Assign first: under `set -e` a failed command substitution only aborts the script in an assignment.
    NOTES_OVERRIDE="$(python3 "${ROOT_DIR}/scripts/release_notes.py" notes --version "${VERSION}" --file "${NOTES_FILE}")"
    HAS_NOTES_OVERRIDE="1"
  else
    CHANGELOG_NOTES="$(python3 "${ROOT_DIR}/scripts/release_notes.py" notes --version "${VERSION}" || true)"
  fi
fi

mkdir -p "${DEST_DIR}"
chmod 0700 "${DEST_DIR}"

TMP_ZIP="${DEST_DIR}/.Desk-macOS-universal.zip.tmp.$$"
TMP_MANIFEST="${DEST_DIR}/.latest.json.tmp.$$"
cleanup() {
  rm -f "${TMP_ZIP}" "${TMP_MANIFEST}"
}
trap cleanup EXIT

cp -p "${SRC_ZIP}" "${TMP_ZIP}"
chmod 0600 "${TMP_ZIP}"

python3 - "${SRC_MANIFEST}" "${TMP_ZIP}" "${TMP_MANIFEST}" "${HAS_NOTES_OVERRIDE}" "${NOTES_OVERRIDE}" "${SIGNING_KEY}" "${EXPECTED_BUNDLE_ID}" "${CHANGELOG_NOTES}" <<'PY'
import base64
import datetime
import hashlib
import json
import os
import pathlib
import stat
import subprocess
import sys
import tempfile

src_manifest_path = pathlib.Path(sys.argv[1])
tmp_zip_path = pathlib.Path(sys.argv[2])
tmp_manifest_path = pathlib.Path(sys.argv[3])
has_notes_override = sys.argv[4] == "1"
notes_override = sys.argv[5]
signing_key_path = pathlib.Path(sys.argv[6])
expected_bundle_id = sys.argv[7].strip()
changelog_notes = sys.argv[8]

key_stat = os.lstat(signing_key_path)
if not stat.S_ISREG(key_stat.st_mode):
    raise SystemExit(f"Signing key is not a regular file: {signing_key_path}")
if key_stat.st_uid != os.geteuid():
    raise SystemExit(f"Signing key is not owned by current user: {signing_key_path}")
if (stat.S_IMODE(key_stat.st_mode) & 0o077) != 0:
    raise SystemExit(
        f"Signing key has overly permissive mode {oct(stat.S_IMODE(key_stat.st_mode))}; run chmod 0600 {signing_key_path}"
    )

manifest = json.loads(src_manifest_path.read_text(encoding="utf-8"))
bundle_id = manifest.get("bundleId")
filename = manifest.get("filename")
download_path = manifest.get("downloadPath")
min_os_version = str(manifest.get("minOsVersion", "")).strip()
archs = manifest.get("arch")

if bundle_id != expected_bundle_id:
    raise SystemExit(f"Invalid bundleId in manifest: {bundle_id!r} (expected {expected_bundle_id!r})")
if filename != "Desk-macOS-universal.zip":
    raise SystemExit(f"Invalid filename in manifest: {filename!r}")
if download_path != "/api/releases/mac/download":
    raise SystemExit(f"Invalid downloadPath in manifest: {download_path!r}")
if not min_os_version:
    raise SystemExit("Missing minOsVersion in manifest")
if not isinstance(archs, list) or "arm64" not in archs or "x86_64" not in archs or len(set(archs)) != len(archs):
    raise SystemExit(f"Manifest arch missing Universal slices: {archs!r}")

version = str(manifest.get("version", "")).strip()
build = manifest.get("build")
if not version or not isinstance(build, int) or build <= 0:
    raise SystemExit(f"Invalid version/build in manifest: version={version!r}, build={build!r}")

hasher = hashlib.sha256()
with tmp_zip_path.open("rb") as f:
    while True:
        chunk = f.read(65536)
        if not chunk:
            break
        hasher.update(chunk)
actual_sha256 = hasher.hexdigest()
actual_size = tmp_zip_path.stat().st_size

expected_sha256 = str(manifest.get("sha256", "")).lower()
expected_size = manifest.get("sizeBytes")
if actual_sha256 != expected_sha256:
    raise SystemExit(f"SHA-256 mismatch: zip={actual_sha256} vs manifest={expected_sha256}")
if actual_size != expected_size:
    raise SystemExit(f"Size mismatch: zip={actual_size} vs manifest={expected_size}")

now_utc = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
manifest["version"] = version
manifest["minOsVersion"] = min_os_version
if has_notes_override:
    manifest["notes"] = notes_override.strip()
    manifest["publishedAt"] = now_utc
elif changelog_notes and not str(manifest.get("notes") or "").strip():
    manifest["notes"] = changelog_notes


def sign_with_ed25519(key_path: pathlib.Path, signed_at: str) -> tuple[str, str, bytes]:
    try:
        from cryptography.hazmat.primitives.asymmetric import ed25519
        from cryptography.hazmat.primitives import serialization

        priv = serialization.load_pem_private_key(key_path.read_bytes(), password=None)
        if not isinstance(priv, ed25519.Ed25519PrivateKey):
            raise SystemExit("Signing key is not an Ed25519 private key")
        pub = priv.public_key()
        pub_raw = pub.public_bytes(
            encoding=serialization.Encoding.Raw,
            format=serialization.PublicFormat.Raw,
        )
        key_id = "ed25519-" + hashlib.sha256(pub_raw).hexdigest()[:16]
        canonical = build_canonical_payload(key_id, signed_at)
        sig_bytes = priv.sign(canonical)
        pub.verify(sig_bytes, canonical)
        return key_id, base64.b64encode(sig_bytes).decode("ascii"), pub_raw
    except ImportError:
        # Fallback to OpenSSL CLI when Python cryptography is unavailable.
        pub_der = subprocess.check_output(
            ["openssl", "pkey", "-in", str(key_path), "-pubout", "-outform", "DER"],
            stderr=subprocess.PIPE,
        )
        if len(pub_der) < 32:
            raise SystemExit("Unexpected Ed25519 public key DER length")
        pub_raw = pub_der[-32:]
        key_id = "ed25519-" + hashlib.sha256(pub_raw).hexdigest()[:16]
        canonical = build_canonical_payload(key_id, signed_at)
        with tempfile.TemporaryDirectory() as td:
            msg_file = pathlib.Path(td) / "msg.bin"
            sig_file = pathlib.Path(td) / "sig.bin"
            msg_file.write_bytes(canonical)
            subprocess.check_call(
                ["openssl", "pkeyutl", "-sign", "-inkey", str(key_path), "-rawin", "-in", str(msg_file), "-out", str(sig_file)],
                stderr=subprocess.PIPE,
            )
            sig_bytes = sig_file.read_bytes()
        if len(sig_bytes) != 64:
            raise SystemExit(f"Unexpected Ed25519 signature length: {len(sig_bytes)}")
        return key_id, base64.b64encode(sig_bytes).decode("ascii"), pub_raw


def build_canonical_payload(key_id: str, signed_at: str) -> bytes:
    fields = [
        ("bundleId", bundle_id),
        ("version", version),
        ("build", str(build)),
        ("minOsVersion", min_os_version),
        ("arch", ",".join(sorted(archs))),
        ("filename", filename),
        ("downloadPath", download_path),
        ("sha256", actual_sha256),
        ("sizeBytes", str(actual_size)),
        ("keyId", key_id),
        ("signedAt", signed_at),
    ]
    for name, value in fields:
        if "\n" in value or "\r" in value:
            raise SystemExit(f"Disallowed newline in signed manifest field: {name}")
    lines = ["desk-mac-release-v1"] + [f"{k}={v}" for k, v in fields]
    return "\n".join(lines).encode("utf-8")


key_id, signature_b64, _ = sign_with_ed25519(signing_key_path, now_utc)
manifest["signature"] = signature_b64
manifest["keyId"] = key_id
manifest["signedAt"] = now_utc

tmp_manifest_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
os.chmod(tmp_manifest_path, 0o600)
print(
    f"[stage-mac] Verified & signed Desk {version} ({build}), {actual_size} bytes, "
    f"sha256={actual_sha256}, keyId={key_id}"
)
PY

# Atomic cutover: move zip first, then latest.json so Desk v2 never points at an older or partial archive.
mv -f "${TMP_ZIP}" "${DEST_DIR}/Desk-macOS-universal.zip"
mv -f "${TMP_MANIFEST}" "${DEST_DIR}/latest.json"
trap - EXIT

echo "[stage-mac] Staged signed live release cleanly in ${DEST_DIR}:"
echo "  ZIP:      ${DEST_DIR}/Desk-macOS-universal.zip"
echo "  Manifest: ${DEST_DIR}/latest.json"
