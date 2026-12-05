#!/usr/bin/env bash

set -euo pipefail

if [[ ! -x /usr/bin/python3 ]] || ! /usr/bin/python3 -c 'import ctypes' 2>/dev/null; then
    echo "This needs /usr/bin/python3. Install Xcode's command line tools with: xcode-select --install" >&2
    exit 1
fi

exec /usr/bin/python3 "$(dirname "$0")/measure_resources.py" "$@"
