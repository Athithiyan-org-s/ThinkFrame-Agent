"""Explicit compatibility launcher; no automatic backend fallback."""
import os
import shutil
import subprocess
import sys
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    cli = root / "node_modules" / "turbo" / "bin" / "turbo"
    node = shutil.which("node")
    if not node or not cli.is_file():
        print("Install the retained client dependencies before selecting rollback.", file=sys.stderr)
        return 1
    environment = dict(os.environ)
    environment["THINKFRAME_PYTHON_PRIMARY"] = "false"
    # Deliberate rollback permits the old implementation only for operations
    # not separately configured to use Python. Keep existing policy flags;
    # never implicitly enable a provider, worker, or service-role credential.
    return subprocess.call([node, str(cli), "dev", *sys.argv[1:]], cwd=root, env=environment)


if __name__ == "__main__":
    sys.exit(main())
