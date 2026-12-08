#!/usr/bin/env python3
"""Create deterministic SHA-256 checksums for build artifacts."""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    artifact_dir = Path(sys.argv[1] if len(sys.argv) > 1 else "build/artifacts")
    if not artifact_dir.is_dir():
        raise SystemExit(f"Artifact directory does not exist: {artifact_dir}")

    files = sorted(
        path for path in artifact_dir.iterdir()
        if path.is_file() and path.name != "SHA256SUMS"
    )
    if not files:
        raise SystemExit(f"No release artifacts found in {artifact_dir}.")

    checksum_file = artifact_dir / "SHA256SUMS"
    with checksum_file.open("w", encoding="utf-8", newline="\n") as output:
        for path in files:
            output.write(f"{sha256_file(path)}  {path.name}\n")

    print(f"Created {checksum_file} for {len(files)} artifact(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
