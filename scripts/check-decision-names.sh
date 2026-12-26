#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec python3 - <<'PY'
from datetime import date
from pathlib import Path
import re
import sys

def valid(name):
    if name == "README.md":
        return True
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9]+(?:-[a-z0-9]+)*\.md", name):
        return False
    try:
        date.fromisoformat(name[:10])
    except ValueError:
        return False
    return True

invalid = sorted(p.name for p in Path("docs/decisions").iterdir() if not valid(p.name))
if invalid:
    print("Name each file in docs/decisions YYYY-MM-DD-few-words.md:", file=sys.stderr)
    print(*invalid, sep="\n", file=sys.stderr)
    sys.exit(1)
PY
