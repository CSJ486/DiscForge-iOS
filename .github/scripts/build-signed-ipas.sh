#!/usr/bin/env bash
set -Eeuo pipefail

# Creates two signed, device-installable IPA files:
#   - Debug: Apple Development certificate + Development profile
#   - Release: Apple Distribution certificate + Ad Hoc profile (Release Testing export)
# All signing material is supplied through environment variables by GitHub Actions.

: "${RUNNER_TEMP:?RUNNER_TEMP must be set by GitHub Actions}"
: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE must be set by GitHub Actions}"
: "${IOS_TEAM_ID:?IOS_TEAM_ID is required}"
: "${IOS_DEVELOPMENT_CERTIFICATE_BASE64:?Development certificate secret is missing}"
: "${IOS_DEVELOPMENT_CERTIFICATE_PASSWORD:?Development certificate password is missing}"
: "${IOS_DEVELOPMENT_PROVISIONING_PROFILE_BASE64:?Development provisioning profile is missing}"
: "${IOS_DISTRIBUTION_CERTIFICATE_BASE64:?Distribution certificate secret is missing}"
: "${IOS_DISTRIBUTION_CERTIFICATE_PASSWORD:?Distribution certificate password is missing}"
: "${IOS_ADHOC_PROVISIONING_PROFILE_BASE64:?Ad Hoc provisioning profile is missing}"
if [[ ! "$IOS_TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "::error::IOS_TEAM_ID must be the 10-character Apple Developer Team ID." >&2
  exit 1
fi

PROJECT_PATH="${PROJECT_PATH:-DiscForge.xcodeproj}"
SCHEME="${SCHEME:-DiscForge}"
BUNDLE_ID="${BUNDLE_ID:-com.csj486.discforge}"
OUTPUT_DIR="${OUTPUT_DIR:-build/artifacts}"
ARCHIVE_DIR="${ARCHIVE_DIR:-build/ipa-archives}"

KEYCHAIN_PATH="${RUNNER_TEMP}/discforge-signing-${GITHUB_RUN_ID:-local}.keychain-db"
KEYCHAIN_PASSWORD="$(openssl rand -hex 24)"
SIGNING_DIR="${RUNNER_TEMP}/discforge-signing-${GITHUB_RUN_ID:-local}"
PROFILE_DIR="${HOME}/Library/MobileDevice/Provisioning Profiles"
DEVELOPMENT_PROFILE_UUID=''
ADHOC_PROFILE_UUID=''

cleanup() {
  if [[ -n "$DEVELOPMENT_PROFILE_UUID" ]]; then
    rm -f "$PROFILE_DIR/${DEVELOPMENT_PROFILE_UUID}.mobileprovision"
  fi
  if [[ -n "$ADHOC_PROFILE_UUID" ]]; then
    rm -f "$PROFILE_DIR/${ADHOC_PROFILE_UUID}.mobileprovision"
  fi
  security default-keychain -d user -s "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1 || true
  security list-keychains -d user -s "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1 || true
  security delete-keychain "$KEYCHAIN_PATH" >/dev/null 2>&1 || true
  rm -rf "$SIGNING_DIR"
}
trap cleanup EXIT

mkdir -p "$SIGNING_DIR" "$PROFILE_DIR" "$OUTPUT_DIR" "$ARCHIVE_DIR"

# Decode base64 secrets in Python to avoid platform-specific base64 flags on macOS.
decode_secret() {
  local secret_name="$1"
  local output_path="$2"
  SECRET_VALUE="${!secret_name}" SECRET_LABEL="$secret_name" OUTPUT_PATH="$output_path" python3 - <<'PY'
import base64
import os
from pathlib import Path

value = "".join(os.environ["SECRET_VALUE"].split())
try:
    payload = base64.b64decode(value, validate=True)
except Exception as exc:
    raise SystemExit(f"Invalid base64 data in {os.environ.get('SECRET_LABEL', 'a signing secret')}: {exc}")
if not payload:
    raise SystemExit("A signing secret decoded to an empty file.")
Path(os.environ["OUTPUT_PATH"]).write_bytes(payload)
PY
}

# Decode certificate and profile data without printing secret contents.
decode_secret IOS_DEVELOPMENT_CERTIFICATE_BASE64 "$SIGNING_DIR/development.p12"
decode_secret IOS_DEVELOPMENT_PROVISIONING_PROFILE_BASE64 "$SIGNING_DIR/development.mobileprovision"
decode_secret IOS_DISTRIBUTION_CERTIFICATE_BASE64 "$SIGNING_DIR/distribution.p12"
decode_secret IOS_ADHOC_PROVISIONING_PROFILE_BASE64 "$SIGNING_DIR/adhoc.mobileprovision"

security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security import "$SIGNING_DIR/development.p12" -k "$KEYCHAIN_PATH" -P "$IOS_DEVELOPMENT_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security import "$SIGNING_DIR/distribution.p12" -k "$KEYCHAIN_PATH" -P "$IOS_DISTRIBUTION_CERTIFICATE_PASSWORD" -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security list-keychains -d user -s "$KEYCHAIN_PATH" "$HOME/Library/Keychains/login.keychain-db"
security default-keychain -d user -s "$KEYCHAIN_PATH"

IDENTITIES="$(security find-identity -v -p codesigning "$KEYCHAIN_PATH")"
if ! grep -Fq 'Apple Development' <<< "$IDENTITIES"; then
  echo "::error::The imported development .p12 does not contain an Apple Development signing identity." >&2
  exit 1
fi
if ! grep -Fq 'Apple Distribution' <<< "$IDENTITIES"; then
  echo "::error::The imported distribution .p12 does not contain an Apple Distribution signing identity." >&2
  exit 1
fi

# Decode, validate, and install a mobile provisioning profile. The profile must
# match both the app bundle identifier and the supplied Apple Team ID.
install_profile() {
  local profile_path="$1"
  local profile_kind="$2"
  local plist_path="${profile_path}.plist"
  local profile_info
  local profile_uuid
  local profile_name

  security cms -D -i "$profile_path" > "$plist_path"
  profile_info="$(PROFILE_PLIST="$plist_path" EXPECTED_TEAM="$IOS_TEAM_ID" EXPECTED_BUNDLE="$BUNDLE_ID" PROFILE_KIND="$profile_kind" python3 - <<'PYPROFILE'
import datetime
import os
import plistlib

with open(os.environ["PROFILE_PLIST"], "rb") as stream:
    profile = plistlib.load(stream)

team = os.environ["EXPECTED_TEAM"]
bundle = os.environ["EXPECTED_BUNDLE"]
kind = os.environ["PROFILE_KIND"]
team_ids = profile.get("TeamIdentifier", [])
app_id = profile.get("Entitlements", {}).get("application-identifier", "")
get_task_allow = profile.get("Entitlements", {}).get("get-task-allow")
expiration = profile.get("ExpirationDate")

if team not in team_ids:
    raise SystemExit(f"{kind} provisioning profile does not belong to IOS_TEAM_ID.")
if not (app_id == f"{team}.{bundle}" or app_id.endswith(f".{bundle}")):
    raise SystemExit(f"{kind} provisioning profile App ID does not match {bundle} (found {app_id!r}).")
if not isinstance(expiration, datetime.datetime) or expiration <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
    raise SystemExit(f"{kind} provisioning profile is expired or has no valid expiration date.")
if kind == "development" and get_task_allow is not True:
    raise SystemExit("The Debug IPA needs a Development provisioning profile with get-task-allow=true.")
if kind == "adhoc" and get_task_allow is not False:
    raise SystemExit("The Release IPA needs an Ad Hoc provisioning profile with get-task-allow=false.")
if kind in {"development", "adhoc"} and not profile.get("ProvisionedDevices"):
    raise SystemExit(f"The {kind} profile has no registered devices.")

print(profile["UUID"])
print(profile.get("Name", ""))
PYPROFILE
)"
  profile_uuid="${profile_info%%$'\n'*}"
  profile_name="${profile_info#*$'\n'}"

  if [[ -z "$profile_uuid" || -z "$profile_name" ]]; then
    echo "::error::Could not read UUID or Name from the ${profile_kind} provisioning profile." >&2
    exit 1
  fi

  cp "$profile_path" "$PROFILE_DIR/${profile_uuid}.mobileprovision"
  printf '%s\n%s\n' "$profile_uuid" "$profile_name"
}

DEVELOPMENT_PROFILE_INFO="$(install_profile "$SIGNING_DIR/development.mobileprovision" development)"
DEVELOPMENT_PROFILE_UUID="${DEVELOPMENT_PROFILE_INFO%%$'\n'*}"
DEVELOPMENT_PROFILE_NAME="${DEVELOPMENT_PROFILE_INFO#*$'\n'}"
ADHOC_PROFILE_INFO="$(install_profile "$SIGNING_DIR/adhoc.mobileprovision" adhoc)"
ADHOC_PROFILE_UUID="${ADHOC_PROFILE_INFO%%$'\n'*}"
ADHOC_PROFILE_NAME="${ADHOC_PROFILE_INFO#*$'\n'}"

write_export_options() {
  local method="$1"
  local profile_uuid="$2"
  local identity="$3"
  local output_path="$4"
  EXPORT_METHOD="$method" EXPORT_PROFILE_UUID="$profile_uuid" EXPORT_IDENTITY="$identity" EXPORT_TEAM="$IOS_TEAM_ID" EXPORT_BUNDLE="$BUNDLE_ID" EXPORT_PATH="$output_path" python3 - <<'PY'
import os
import plistlib
options = {
    "method": os.environ["EXPORT_METHOD"],
    "teamID": os.environ["EXPORT_TEAM"],
    "signingStyle": "manual",
    "signingCertificate": os.environ["EXPORT_IDENTITY"],
    "provisioningProfiles": {
        os.environ["EXPORT_BUNDLE"]: os.environ["EXPORT_PROFILE_UUID"]
    },
    "stripSwiftSymbols": os.environ["EXPORT_METHOD"] != "debugging",
}
with open(os.environ["EXPORT_PATH"], "wb") as stream:
    plistlib.dump(options, stream, fmt=plistlib.FMT_XML, sort_keys=True)
PY
}

archive_and_export() {
  local configuration="$1"
  local identity="$2"
  local profile_uuid="$3"
  local profile_name="$4"
  local export_method="$5"
  local archive_path="${ARCHIVE_DIR}/DiscForge-${configuration}.xcarchive"
  local export_options="${SIGNING_DIR}/ExportOptions-${configuration}.plist"
  local export_dir="${RUNNER_TEMP}/discforge-export-${configuration}"
  local output_ipa="${OUTPUT_DIR}/DiscForge-${configuration}-iOS.ipa"

  write_export_options "$export_method" "$profile_uuid" "$identity" "$export_options"

  echo "Archiving ${configuration} device build..."
  xcodebuild \
    -project "$PROJECT_PATH" \
    -scheme "$SCHEME" \
    -configuration "$configuration" \
    -destination 'generic/platform=iOS' \
    -archivePath "$archive_path" \
    -derivedDataPath "${RUNNER_TEMP}/discforge-derived-${configuration}" \
    DEVELOPMENT_TEAM="$IOS_TEAM_ID" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="$identity" \
    PROVISIONING_PROFILE_SPECIFIER="$profile_name" \
    CODE_SIGNING_REQUIRED=YES \
    CODE_SIGNING_ALLOWED=YES \
    SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
    archive

  echo "Exporting ${configuration} IPA (${export_method})..."
  rm -rf "$export_dir"
  mkdir -p "$export_dir"
  xcodebuild \
    -exportArchive \
    -archivePath "$archive_path" \
    -exportOptionsPlist "$export_options" \
    -exportPath "$export_dir"

  local found_ipa=''
  while IFS= read -r -d '' candidate; do
    found_ipa="$candidate"
    break
  done < <(find "$export_dir" -type f -name '*.ipa' -print0)

  if [[ -z "$found_ipa" || ! -s "$found_ipa" ]]; then
    echo "::error::Xcode did not export a non-empty ${configuration} IPA." >&2
    find "$export_dir" -print >&2 || true
    exit 1
  fi

  cp "$found_ipa" "$output_ipa"
  test -s "$output_ipa"
  echo "Created ${output_ipa}"
}

archive_and_export Debug 'Apple Development' "$DEVELOPMENT_PROFILE_UUID" "$DEVELOPMENT_PROFILE_NAME" debugging
archive_and_export Release 'Apple Distribution' "$ADHOC_PROFILE_UUID" "$ADHOC_PROFILE_NAME" release-testing

echo 'Signed Debug and Release IPA exports completed successfully.'
