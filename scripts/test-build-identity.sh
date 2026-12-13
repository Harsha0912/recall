#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/build-identity.sh
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
export HOME="$fixture"

head_sha=0123456789abcdef0123456789abcdef01234567
fixture_changes=""
schema_value=17

export GIT_DIR="$fixture/other"

git() {
    [[ -z "${GIT_DIR:-}" ]] || return 1
    case "$1" in
        ls-files) return 0 ;;
        rev-parse) printf '%s\n' "$head_sha" ;;
        status) printf '%s\n' "$fixture_changes"; return "${status_code:-0}" ;;
        *) return 1 ;;
    esac
}

fixture_cli() {
    [[ "$*" == "version --schema" ]] || return 1
    printf '%s\n' "$schema_value"
}

expect_unstamped() {
    plutil -create xml1 Info.plist
    stamp_build_identity "$1" fixture_cli Info.plist
    /usr/bin/python3 -c 'import plistlib; assert plistlib.load(open("Info.plist", "rb")) == {}'
}

expect_unstamped "$(clean_source_revision || true)"
mkdir .git
revision="$(clean_source_revision)"
plutil -create xml1 Info.plist
stamp_build_identity "$revision" fixture_cli Info.plist
/usr/bin/python3 - <<'PY'
import plistlib

with open("Info.plist", "rb") as file:
    assert plistlib.load(file) == {
        "RecallRevision": "0123456789abcdef0123456789abcdef01234567",
        "RecallSchemaVersion": 17,
    }
PY

for fixture_changes in " M Package.swift" "M  Package.swift" "?? Sources/New.swift"; do
    dirty="$(clean_source_revision || true)"
    expect_unstamped "$revision"
    fixture_changes=""
    expect_unstamped "$dirty"
done

status_code=1
expect_unstamped "$revision"
status_code=0
head_sha=abcdef0
expect_unstamped "$(clean_source_revision || true)"
head_sha=abcdef0123456789abcdef0123456789abcdef01
expect_unstamped "$revision"

head_sha="$revision"
for schema_value in 0 -1 1.2.3 ""; do
    if stamp_build_identity "$revision" fixture_cli Info.plist 2>/dev/null; then
        echo "Accepted invalid schema version '$schema_value'" >&2
        exit 1
    fi
done
echo "Build identity checks passed"
