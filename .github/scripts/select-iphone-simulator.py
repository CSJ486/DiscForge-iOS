#!/usr/bin/env python3
"""Select an installed iPhone simulator UDID from simctl JSON output."""
from __future__ import annotations

import json
import re
import subprocess
import sys


def version_key(value: str) -> tuple[int, ...]:
    numbers = re.findall(r"\d+", value)
    return tuple(int(number) for number in numbers) if numbers else (0,)


def main() -> int:
    result = subprocess.run(
        ["xcrun", "simctl", "list", "devices", "available", "--json"],
        check=True,
        capture_output=True,
        text=True,
    )
    payload = json.loads(result.stdout)
    candidates: list[tuple[tuple[int, ...], str, str]] = []

    for runtime, devices in payload.get("devices", {}).items():
        for device in devices:
            name = str(device.get("name", ""))
            udid = str(device.get("udid", ""))
            if not device.get("isAvailable", False) or not udid:
                continue
            if not name.lower().startswith("iphone"):
                continue
            if "duo" in name.lower():
                continue
            candidates.append((version_key(runtime), name, udid))

    if not candidates:
        raise SystemExit("No available non-Duo iPhone simulator was found.")

    candidates.sort(reverse=True)
    _, name, udid = candidates[0]
    print(f"Selected simulator: {name} ({udid})", file=sys.stderr)
    print(udid)
    return 0


if __name__ == "__main__":
    sys.exit(main())
