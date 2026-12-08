#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

count=0
while IFS= read -r -d '' source_file; do
  swiftc -frontend -parse "$source_file"
  count=$((count + 1))
done < <(find DiscForge DiscForgeTests -type f -name '*.swift' -print0)

if (( count == 0 )); then
  echo "::error::No Swift source files were found." >&2
  exit 1
fi
echo "Parsed ${count} Swift source/test file(s)."
