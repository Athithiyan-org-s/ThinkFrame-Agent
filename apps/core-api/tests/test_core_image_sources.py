"""Exercise the explicit Core API build context without a Docker daemon."""
import ast
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]


def test_core_image_includes_transitive_local_imports():
    # The public web and maintenance profiles deliberately have narrower contexts.
    rules = (ROOT / ".dockerignore").read_text().splitlines()
    allowed = {line[1:] for line in rules if line.startswith("!")}
    copied = {source for line in (ROOT / "Dockerfile").read_text().splitlines()
              if line.startswith("COPY ") for source in line.split()[1:-1] if source.endswith(".py")}
    assert {"main.py", "aai_worker.py", "workflow_worker.py"} <= copied
    assert not copied - allowed
    local = {path.stem for path in ROOT.glob("*.py")}
    for source in sorted(copied):
        for node in ast.walk(ast.parse((ROOT / source).read_text(), filename=source)):
            if isinstance(node, ast.ImportFrom):
                imports = [node.module or ""]
            elif isinstance(node, ast.Import):
                imports = [entry.name for entry in node.names]
            else:
                continue
            for name in imports:
                module = name.split(".")[0]
                if module in local:
                    assert module + ".py" in copied, f"{source} requires {module} in the Core API image"
