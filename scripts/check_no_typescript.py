"""Final migration gate: count actual tracked TypeScript files, not Linguist."""

import subprocess
import sys
from pathlib import PurePosixPath


def main() -> int:
    result = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True)
    paths = result.stdout.decode("utf-8", errors="surrogateescape").split("\0")
    remaining = sorted(path for path in paths if PurePosixPath(path).suffix.lower() in {".ts", ".tsx", ".mts", ".cts"})
    for path in remaining:
        print(path)
    print(f"Tracked TypeScript files remaining: {len(remaining)}")
    return 1 if remaining else 0


if __name__ == "__main__":
    sys.exit(main())
