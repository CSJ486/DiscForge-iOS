#!/usr/bin/env bash
set -Eeuo pipefail

# Build structurally valid, but NOT installable, IPA containers from unsigned
# iOS device archives. These are CI inspection artifacts only. A signed IPA
# requires Apple's signing certificate and a matching provisioning profile.

DEBUG_ARCHIVE="${1:-build/archives/DiscForge-Debug.xcarchive}"
RELEASE_ARCHIVE="${2:-build/archives/DiscForge-Release.xcarchive}"
OUTPUT_DIR="${3:-build/artifacts}"
BUNDLE_ID="${BUNDLE_ID:-com.csj486.discforge}"
APP_NAME="${APP_NAME:-DiscForge}"

if [[ ! "$BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
  echo "::error::Invalid expected bundle identifier: ${BUNDLE_ID}" >&2
  exit 1
fi

for tool in ditto zip unzip python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "::error::Required packaging tool not found: ${tool}" >&2
    exit 1
  fi
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
TEMP_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
TEMP_DIR="$(mktemp -d "${TEMP_ROOT%/}/discforge-unsigned-ipa.XXXXXX")"
cleanup() {
  rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

package_one() {
  local configuration="$1"
  local archive_path="$2"
  local app_path="${archive_path}/Products/Applications/${APP_NAME}.app"
  local output_path="${OUTPUT_DIR}/DiscForge-${configuration}-iOS-Unsigned.ipa"
  local work_path="${TEMP_DIR}/${configuration}"
  local payload_path="${work_path}/Payload/${APP_NAME}.app"

  if [[ ! -d "$app_path" ]]; then
    echo "::error::Missing ${configuration} app bundle in archive: ${app_path}" >&2
    exit 1
  fi
  if [[ ! -s "${app_path}/Info.plist" ]]; then
    echo "::error::${configuration} app bundle has no Info.plist." >&2
    exit 1
  fi

  python3 - "${app_path}/Info.plist" "$BUNDLE_ID" <<'PY'
import plistlib
import sys
from pathlib import Path

plist_path = Path(sys.argv[1])
expected_bundle_id = sys.argv[2]
with plist_path.open("rb") as stream:
    info = plistlib.load(stream)
actual_bundle_id = info.get("CFBundleIdentifier")
if actual_bundle_id != expected_bundle_id:
    raise SystemExit(
        f"Bundle identifier mismatch: expected {expected_bundle_id!r}, "
        f"found {actual_bundle_id!r}."
    )
if not info.get("CFBundleExecutable"):
    raise SystemExit("App Info.plist is missing CFBundleExecutable.")
PY

  rm -rf "$work_path" "$output_path"
  mkdir -p "$(dirname "$payload_path")"
  ditto "$app_path" "$payload_path"
  (
    cd "$work_path"
    zip -qry -y "$output_path" Payload
  )

  if [[ ! -s "$output_path" ]]; then
    echo "::error::Failed to create ${configuration} unsigned IPA." >&2
    exit 1
  fi
  if ! unzip -Z1 "$output_path" | grep -Fqx "Payload/${APP_NAME}.app/Info.plist"; then
    echo "::error::${configuration} IPA does not contain the expected Payload app structure." >&2
    exit 1
  fi

  echo "Created unsigned (not installable) IPA: ${output_path}"
}

package_one Debug "$DEBUG_ARCHIVE"
package_one Release "$RELEASE_ARCHIVE"
