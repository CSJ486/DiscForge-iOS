#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "::error::XcodeGen is not installed. Install XcodeGen 2.48.0 or later." >&2
  exit 1
fi

VERSION="$(xcodegen --version | awk '{print $NF}')"
python3 - "$VERSION" <<'PY'
import re
import sys

def parts(value: str) -> tuple[int, ...]:
    match = re.match(r"^(\d+(?:\.\d+){1,2})", value)
    if not match:
        raise SystemExit(f"Unable to parse XcodeGen version: {value!r}")
    return tuple(int(part) for part in match.group(1).split("."))

actual = parts(sys.argv[1])
required = (2, 48, 0)
if actual < required:
    raise SystemExit(f"XcodeGen {sys.argv[1]} is too old; 2.48.0 or later is required.")
print(f"XcodeGen {sys.argv[1]} satisfies the minimum version {'.'.join(map(str, required))}.")
PY

xcodegen generate --spec project.yml
PROJECT="DiscForge.xcodeproj/project.pbxproj"
test -s "$PROJECT"
plutil -lint "$PROJECT"

LISTING="$(xcodebuild -list -project DiscForge.xcodeproj)"
printf '%s\n' "$LISTING"
if ! grep -Fq 'DiscForge' <<<"$LISTING"; then
  echo "::error::The generated Xcode project does not expose the DiscForge scheme." >&2
  exit 1
fi
if ! grep -Fq 'DiscForgeTests' <<<"$LISTING"; then
  echo "::error::The generated Xcode project does not expose DiscForgeTests." >&2
  exit 1
fi

SETTINGS="$(xcodebuild -showBuildSettings -project DiscForge.xcodeproj -scheme DiscForge -configuration Debug)"
grep -Eq 'IPHONEOS_DEPLOYMENT_TARGET = 18\.0' <<<"$SETTINGS" || {
  echo "::error::The generated project does not retain the iOS 18.0 deployment target." >&2
  exit 1
}
grep -Fq 'PRODUCT_BUNDLE_IDENTIFIER = com.csj486.discforge' <<<"$SETTINGS" || {
  echo "::error::The generated project has an unexpected app bundle identifier." >&2
  exit 1
}

TEST_SETTINGS="$(xcodebuild -showBuildSettings -project DiscForge.xcodeproj -target DiscForgeTests -configuration Debug)"
grep -Fq 'DiscForge.app/DiscForge' <<<"$TEST_SETTINGS" || {
  echo "::error::DiscForgeTests is missing its TEST_HOST app executable setting." >&2
  exit 1
}
echo "Xcode project generated and validated successfully."
