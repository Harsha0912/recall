#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/build-identity.sh
preflight="$PWD/scripts/check-verification-app.sh"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
export HOME="$fixture"

head_sha=0123456789abcdef0123456789abcdef01234567
fixture_changes=""
schema_value=17
commit_date=1797918118

export GIT_DIR="$fixture/other"

git() {
    [[ -z "${GIT_DIR:-}" ]] || return 1
    case "$1" in
        ls-files) return 0 ;;
        rev-parse) printf '%s\n' "$head_sha" ;;
        log) [[ "$*" == "log -1 --no-show-signature --format=%ct $head_sha" ]] && printf '%s\n' "$commit_date" ;;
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
        "RecallCommitDate": 1797918118,
    }
PY

for commit_date in "" 0 -1797918118 17979181180000 1797918118.5 "1797918118 x" yesterday; do
    plutil -create xml1 Info.plist
    stamp_build_identity "$revision" fixture_cli Info.plist
    /usr/bin/python3 -c 'import plistlib; assert sorted(plistlib.load(open("Info.plist", "rb"))) == ["RecallRevision", "RecallSchemaVersion"]'
done
commit_date=1797918118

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
expect_preflight_refusal() {
    local output
    if output="$(bash "$preflight" Fixture.app "$1" 2>&1)" || [[ "$output" != "error: $2" ]]; then
        echo "Unexpected preflight result: $output" >&2
        exit 1
    fi
}

mkdir -p Fixture.app/Contents
plist=Fixture.app/Contents/Info.plist
plutil -create xml1 "$plist"
schema_value=17
stamp_build_identity "$revision" fixture_cli "$plist"
expect_preflight_refusal "$revision" "missing verification-only marker"
plutil -create xml1 "$plist"
fixture_changes=" M Package.swift"
if stamp_verification_identity "$revision" "$plist" 2>/dev/null; then
    echo "Accepted dirty verification source" >&2
    exit 1
fi
expect_preflight_refusal "$revision" "verification revision mismatch"
fixture_changes=""
plutil -create xml1 "$plist"
stamp_verification_identity "$revision" "$plist"
expect_preflight_refusal abcdef0123456789abcdef0123456789abcdef01 "verification revision mismatch"
expect_preflight_refusal "$revision" "invalid verification bundle or signature"
for field in RecallGoogleClientID RecallGoogleClientSecret; do
    plutil -insert "$field" -string fixture "$plist"
    expect_preflight_refusal "$revision" "verification bundle contains a Drive client"
    plutil -remove "$field" "$plist"
done
/usr/bin/python3 - <<'PYTHON'
import plistlib

with open("Fixture.app/Contents/Info.plist", "rb") as file:
    assert plistlib.load(file) == {
        "RecallVerificationOnly": True,
        "RecallVerificationRevision": "0123456789abcdef0123456789abcdef01234567",
    }
PYTHON
(
    unset RECALL_UPDATE_CHANNEL RECALL_UPDATE_REVIEW_KEY RECALL_UPDATE_SEQUENCE
    plist=Shipping.plist
    plutil -create xml1 "$plist"
    stamp_build_identity "$revision" fixture_cli "$plist"
    cp "$plist" Expected.plist
    stamp_update_channel "$revision" "$plist" - 1
    cmp "$plist" Expected.plist

    expect_channel_refusal() {
        if stamp_update_channel "$1" "$plist" "$2" "$3" > Refusal.log 2>&1; then
            echo "Accepted ineligible update-channel metadata" >&2
            exit 1
        fi
        [[ "$(cat Refusal.log)" == "error: $4" ]]
        cmp "$plist" Expected.plist
    }

    channel="Personal-Preview_1.0"
    review_key="$(/usr/bin/python3 -c 'import base64; print(base64.b64encode(bytes([1]) * 32).decode())')"
    zero_key="$(printf '%043d=' 0 | tr 0 A)"
    sequence=18446744073709551615
    signing_identity=synthetic-identity

    RECALL_UPDATE_CHANNEL="$channel" expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_REVIEW_KEY"
    RECALL_UPDATE_REVIEW_KEY="$review_key" RECALL_UPDATE_SEQUENCE="$sequence" \
        expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_CHANNEL"
    RECALL_UPDATE_CHANNEL="$channel" RECALL_UPDATE_REVIEW_KEY="$review_key" \
        expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_SEQUENCE"
    RECALL_UPDATE_CHANNEL="" expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_CHANNEL"

    export RECALL_UPDATE_CHANNEL="$channel" RECALL_UPDATE_REVIEW_KEY="$review_key" RECALL_UPDATE_SEQUENCE="$sequence"
    for invalid_channel in -preview "team preview" "é" "$(printf '%065d' 1)" $'preview\n'; do
        RECALL_UPDATE_CHANNEL="$invalid_channel" \
            expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_CHANNEL"
    done
    for invalid_key in "$zero_key" "${review_key%=}" "${review_key%??}F=" "${review_key}=" "AQ=="; do
        RECALL_UPDATE_REVIEW_KEY="$invalid_key" \
            expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_REVIEW_KEY"
    done
    for invalid_sequence in 0 01 -1 +1 1.0 18446744073709551616 999999999999999999999 $'1\n'; do
        RECALL_UPDATE_SEQUENCE="$invalid_sequence" \
            expect_channel_refusal "$revision" "$signing_identity" 0 "invalid or missing RECALL_UPDATE_SEQUENCE"
    done

    expect_channel_refusal "$revision" - 0 "update channel requires a normally signed shipping build"
    expect_channel_refusal "$revision" "" 0 "update channel requires a normally signed shipping build"
    expect_channel_refusal "$revision" "$signing_identity" 1 "update channel requires a normally signed shipping build"
    fixture_changes=" M Package.swift"
    expect_channel_refusal "$revision" "$signing_identity" 0 "update channel requires a clean, stamped source revision"
    fixture_changes=""
    expect_channel_refusal "" "$signing_identity" 0 "update channel requires a clean, stamped source revision"
    plutil -create xml1 "$plist"
    cp "$plist" Expected.plist
    expect_channel_refusal "$revision" "$signing_identity" 0 "update channel requires a clean, stamped source revision"

    stamp_build_identity "$revision" fixture_cli "$plist"
    stamp_update_channel "$revision" "$plist" "$signing_identity" 0
    /usr/bin/python3 - <<'PYTHON'
import os
import plistlib

with open("Shipping.plist", "rb") as file:
    assert plistlib.load(file) == {
        "RecallRevision": "0123456789abcdef0123456789abcdef01234567",
        "RecallSchemaVersion": 17,
        "RecallCommitDate": 1797918118,
        "RecallUpdateChannel": os.environ["RECALL_UPDATE_CHANNEL"],
        "RecallUpdateReviewKey": os.environ["RECALL_UPDATE_REVIEW_KEY"],
        "RecallUpdateSequence": os.environ["RECALL_UPDATE_SEQUENCE"],
    }
PYTHON
    plutil -create xml1 "$plist"
    stamp_build_identity "$revision" fixture_cli "$plist"
    RECALL_UPDATE_CHANNEL="$(printf '%064d' 1)" RECALL_UPDATE_SEQUENCE=1 \
        stamp_update_channel "$revision" "$plist" "$signing_identity" 0
    [[ "$(plutil -extract RecallUpdateSequence raw -expect string "$plist")" == 1 ]]
)

echo "Build identity checks passed"
