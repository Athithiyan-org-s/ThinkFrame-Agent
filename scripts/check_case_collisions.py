"""Reject Git paths that cannot coexist on case-insensitive Windows filesystems."""

import subprocess
import sys
import unicodedata
from collections import defaultdict
from collections.abc import Iterable


def collisions(paths: Iterable[str]) -> list[list[str]]:
    groups: dict[str, set[str]] = defaultdict(set)
    for path in paths:
        if not path:
            continue
        parts = path.split("/")
        # Include directory prefixes: Docs/a and docs/b also conflict.
        for count in range(1, len(parts) + 1):
            prefix = "/".join(parts[:count])
            key = unicodedata.normalize("NFC", prefix).casefold()
            groups[key].add(prefix)
    return sorted(sorted(group) for group in groups.values() if len(group) > 1)


def main() -> int:
    result = subprocess.run(["git", "ls-files", "-z"], check=True, capture_output=True)
    paths = result.stdout.decode("utf-8", errors="surrogateescape").split("\0")
    conflicts = collisions(paths)
    for group in conflicts:
        print("Case-insensitive path collision: " + " | ".join(group))
    if conflicts:
        return 1
    print("No case-insensitive tracked path collisions.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
