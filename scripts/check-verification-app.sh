#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! "$2" =~ ^[0-9a-f]{40}$ ]]; then
    echo "Usage: bash scripts/check-verification-app.sh BUNDLE EXPECTED_REVISION" >&2
    exit 2
fi

app="$1"
plist="$app/Contents/Info.plist"
if [[ ! -d "$app" || -L "$app" || ! -f "$plist" || -L "$plist" ]] ||
    [[ "$(/usr/bin/plutil -extract RecallVerificationOnly raw -expect bool "$plist" 2>/dev/null)" != true ]]; then
    echo "error: missing verification-only marker" >&2
    exit 1
fi
if [[ "$(/usr/bin/plutil -extract RecallVerificationRevision raw -expect string "$plist" 2>/dev/null)" != "$2" ]]; then
    echo "error: verification revision mismatch" >&2
    exit 1
fi
for field in RecallGoogleClientID RecallGoogleClientSecret; do
    if /usr/bin/plutil -type "$field" "$plist" >/dev/null 2>&1; then
        echo "error: verification bundle contains a Drive client" >&2
        exit 1
    fi
done
if [[ ! -x "$app/Contents/MacOS/RecallApp" || ! -x "$app/Contents/MacOS/recall" ]] ||
    ! /usr/bin/codesign --verify --deep --strict -R='anchor apple generic' "$app" >/dev/null 2>&1; then
    echo "error: invalid verification bundle or signature" >&2
    exit 1
fi
echo "Verified lab build $2"
