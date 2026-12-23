#!/usr/bin/env bash

set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
source "$scripts/lib/build-signing.sh"
source "$scripts/release-values.sh"
source "$scripts/lib/release-values.sh"
version_file="$scripts/../Sources/RecallCore/RecallVersion.swift"

fail() {
    echo "error: $1" >&2
    exit 1
}

refuses() {
    local expected="$1" output
    shift
    if output="$("$@" 2>&1)"; then
        fail "Accepted: $expected"
    fi
    [[ "$output" == *"$expected"* ]] || fail "Expected '$expected', got '$output'"
}

check_release_values "$version_file" || fail "The values in scripts/release-values.sh don't work"
chosen="$RELEASE_FEED_PUBLIC_KEY"
made_up_key "$chosen" && fail "The release's update key looks made up"
(
    export RECALL_SHIPPING=1
    unset RECALL_FEED_PUBLIC_KEY
    use_release_feed_key
    [[ -n "$chosen" && "$RECALL_FEED_PUBLIC_KEY" == "$chosen" ]]
) || fail "A shipping build doesn't get the release's update key"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
printf 'public enum RecallVersion {\n    public static let current = "2.3.4"\n}\n' >"$work/Version.swift"
key="$(printf '%032d' 7 | base64)"
RELEASE_VERSION="2.3.4" RELEASE_MINIMUM_MACOS="15.0" RELEASE_FEED_PUBLIC_KEY="$key" RELEASE_GOOGLE_DRIVE="on" RELEASE_DECIDED="yes"
made_up="$key"
key="$(/usr/bin/python3 -IB -c 'import base64; print(base64.b64encode(bytes(range(120, 152))).decode())')"
check_release_values "$work/Version.swift"

RELEASE_VERSION="2.3.5" refuses "says 2.3.4, but" check_release_values "$work/Version.swift"
RELEASE_VERSION="2.3" refuses "must look like" check_release_values "$work/Version.swift"
refuses "says nothing" check_release_values /dev/null
for macos in 13.0 20.0 15 ""; do
    RELEASE_MINIMUM_MACOS="$macos" refuses "from 14.0 on" check_release_values "$work/Version.swift"
done
RELEASE_FEED_PUBLIC_KEY="short" refuses "not an update key" check_release_values "$work/Version.swift"
RELEASE_FEED_PUBLIC_KEY="$(printf 'A%.0s' {1..43})=" refuses "not an update key" check_release_values "$work/Version.swift"
RELEASE_GOOGLE_DRIVE="maybe" refuses "on or off" check_release_values "$work/Version.swift"

RELEASE_DECIDED="maybe" refuses "yes or no" check_release_values "$work/Version.swift"
export RECALL_SHIPPING=1
refuses "made-up key" check_release_values "$work/Version.swift"
RELEASE_FEED_PUBLIC_KEY="" refuses "is missing" check_release_values "$work/Version.swift"
RELEASE_DECIDED="no" refuses "aren't decided yet" check_release_values "$work/Version.swift"
RELEASE_DECIDED="no" RECALL_FEED_PUBLIC_KEY="$made_up" check_release_values "$work/Version.swift" ||
    fail "A practice build needs its own key only"
RELEASE_FEED_PUBLIC_KEY="$key"
check_release_values "$work/Version.swift" || fail "Refused a real key"
unset RECALL_SHIPPING

used_key() (
    use_release_feed_key
    printf '%s' "${RECALL_FEED_PUBLIC_KEY-none}"
)
unset RECALL_FEED_PUBLIC_KEY RECALL_SHIPPING RECALL_GOOGLE_CLIENT_ID RECALL_GOOGLE_CLIENT_SECRET
[[ "$(used_key)" == none ]] || fail "An ordinary build got the update key"
[[ "$(RECALL_SHIPPING=1 used_key)" == "$key" ]] || fail "A shipping build has the wrong update key"
[[ "$(RECALL_SHIPPING=1 RECALL_FEED_PUBLIC_KEY=practice used_key)" == practice ]] || fail "A practice key was ignored"

client() (
    code=0
    adds_google_client 2>/dev/null || code=$?
    printf '%s' "$code"
)
[[ "$(client)" == 1 ]] || fail "Added a Google client that isn't there"
[[ "$(RECALL_SHIPPING=1 client)" == 2 ]] || fail "Google Drive is on, but a missing client was accepted"
export RECALL_GOOGLE_CLIENT_ID=id RECALL_GOOGLE_CLIENT_SECRET=secret
[[ "$(client)" == 0 && "$(RECALL_SHIPPING=1 client)" == 0 ]] || fail "Left out the Google client"
for bad in "" " " "se cret" "se'cret" 'se"cret' "secret "; do
    [[ "$(RECALL_SHIPPING=1 RECALL_GOOGLE_CLIENT_SECRET="$bad" client)" == 2 ]] || fail "Accepted a damaged client secret"
    [[ "$(RECALL_SHIPPING=1 RECALL_GOOGLE_CLIENT_ID="$bad" client)" == 2 ]] || fail "Accepted a damaged client ID"
    [[ "$(RECALL_GOOGLE_CLIENT_SECRET="$bad" client)" == 1 ]] || fail "An ordinary build took a damaged client"
done
/usr/bin/plutil -create xml1 "$work/Info.plist"
write_google_client "$work/Info.plist" || fail "The Google client wasn't saved"
[[ "$(/usr/bin/plutil -extract RecallGoogleClientID raw "$work/Info.plist")" == id ]] || fail "Wrong client ID"
[[ "$(/usr/bin/plutil -extract RecallGoogleClientSecret raw "$work/Info.plist")" == secret ]] || fail "Wrong client secret"
refuses "wasn't saved in the app" write_google_client "$work/missing/Info.plist"
RELEASE_GOOGLE_DRIVE="off"
[[ "$(client)" == 0 ]] || fail "An ordinary build lost its Google client"
[[ "$(RECALL_SHIPPING=1 client)" == 1 ]] || fail "A shipping build published the Google client"

grep -q '<string>$RELEASE_MINIMUM_MACOS</string>' "$scripts/build-app.sh" || fail "The oldest macOS isn't in the app"
echo "Release values passed"
