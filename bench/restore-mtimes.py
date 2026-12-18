#!/usr/bin/env python3
"""Put back the file modification times listed in data/e28/mtimes.json (git does not store them).

analyse.py times the gate and KBS steps from these mtimes, so run this once after a checkout:
    python3 bench/restore-mtimes.py data/e28
"""
import json
import os
import sys
from pathlib import Path


# Apply every mtime in the manifest.
def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else "data/e28")
    manifest = json.loads((root / "mtimes.json").read_text())
    for rel, ns in manifest.items():
        os.utime(root / rel, ns=(ns, ns))
    print(f"restored {len(manifest)} mtimes under {root}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
