#!/bin/bash
set -u -o pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -sm)" = 'Darwin arm64' ] || { echo NOT_A_MAC; exit 19; }
[ "${RECALL_CLOUD_JOB:-}" = 1 ] && [ "${GITHUB_ACTIONS:-}" = true ] && [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] && [ "$(id -un)" = runner ] || { echo ONLY_FOR_GITHUBS_OWN_MACS; exit 3; }
work=$(mktemp -d /private/tmp/taptry.XXXXXXXX) || exit 20
label="macOS $(sw_vers -productVersion)"
for name in hands tap; do
    xcrun swiftc -O -swift-version 5 "$here/$name.swift" -o "$work/$name" > "$work/$name.log" 2>&1 || { grep error: "$work/$name.log" | head; echo "STOPPED $name does not compile"; exit 25; }
done
/usr/bin/python3 -I -B "$here/try.py" "$work" "$label"
code=$?
echo "DONE $label $code"
exit "$code"
