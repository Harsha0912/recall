#!/bin/bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

undated=$(ls docs/decisions | grep -Ev '^(README|[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9-]+)\.md$' || true)
if [[ -n "$undated" ]]; then
  echo "Name each file in docs/decisions YYYY-MM-DD-few-words.md:" >&2
  echo "$undated" >&2
  exit 1
fi
