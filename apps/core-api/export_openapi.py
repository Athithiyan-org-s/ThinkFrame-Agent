"""Export the private API description from the installed, pinned FastAPI version."""

import json
from pathlib import Path

from main import app

OUTPUT = Path(__file__).with_name("openapi.json")

if __name__ == "__main__":
    OUTPUT.write_text(json.dumps(app.openapi(), indent=2, ensure_ascii=False) + "\n")
