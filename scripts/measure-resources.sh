#!/usr/bin/env bash
# Measures how much CPU, memory, battery and disk the running Recall app uses,
# and writes a CSV plus a summary under bench/resources/.
#
# Usage:
#   scripts/measure-resources.sh                    # one hour, the running RecallApp
#   scripts/measure-resources.sh --minutes 5 --note "Xcode open"
#   scripts/measure-resources.sh --baseline         # same sampling with Recall quit
#   scripts/measure-resources.sh --compare RUN.csv BASELINE.csv
#   scripts/measure-resources.sh --self-test
#   scripts/measure-resources.sh --help             # every option
#
# bench/resources/README.md explains how to do a run you can trust.
#
# The work happens in measure_resources.py next to this file. It is Python
# because the exact CPU, memory and energy numbers come from macOS functions
# that Python can call and bash cannot (the top of that file says more).
# We call /usr/bin/python3, the copy that comes with Xcode's command line
# tools, so a Homebrew or project virtualenv Python cannot change the result.
# It needs no sudo and no extra packages.

set -euo pipefail

if [[ ! -x /usr/bin/python3 ]] || ! /usr/bin/python3 -c 'import ctypes' 2>/dev/null; then
    echo "This needs /usr/bin/python3. Install Xcode's command line tools with: xcode-select --install" >&2
    exit 1
fi

exec /usr/bin/python3 "$(dirname "$0")/measure_resources.py" "$@"
