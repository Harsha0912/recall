#!/usr/bin/env bash

check_release_values() (
    local source="$1" compiled
    export LC_ALL=C
    if [[ ! "$RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo "error: RELEASE_VERSION must look like 1.0.1" >&2
        return 1
    fi
    compiled="$(sed -n 's/.*static let current = "\(.*\)"$/\1/p' "$source")"
    if [[ "$compiled" != "$RELEASE_VERSION" ]]; then
        echo "error: RecallVersion.swift says ${compiled:-nothing}, but scripts/release-values.sh says $RELEASE_VERSION" >&2
        return 1
    fi
    if [[ ! "$RELEASE_MINIMUM_MACOS" =~ ^(1[4-9]|2[6-9])\.[0-9]+$ ]]; then
        echo "error: RELEASE_MINIMUM_MACOS must be a macOS version from 14.0 on" >&2
        return 1
    fi
    if [[ -n "$RELEASE_FEED_PUBLIC_KEY" ]] &&
        { [[ ! "$RELEASE_FEED_PUBLIC_KEY" =~ $RECALL_FEED_KEY_PATTERN ]] || [[ "$RELEASE_FEED_PUBLIC_KEY" =~ ^A{43}=$ ]]; }; then
        echo "error: RELEASE_FEED_PUBLIC_KEY is not an update key" >&2
        return 1
    fi
    if [[ "$RELEASE_GOOGLE_DRIVE" != on && "$RELEASE_GOOGLE_DRIVE" != off ]]; then
        echo "error: RELEASE_GOOGLE_DRIVE must be on or off" >&2
        return 1
    fi
    if [[ "$RELEASE_DECIDED" != yes && "$RELEASE_DECIDED" != no ]]; then
        echo "error: RELEASE_DECIDED must be yes or no" >&2
        return 1
    fi
    if ! shipping_build || [[ -n "${RECALL_FEED_PUBLIC_KEY+x}" ]]; then
        return 0
    fi
    if [[ "$RELEASE_DECIDED" != yes ]]; then
        echo "error: the values in scripts/release-values.sh aren't decided yet" >&2
        return 1
    fi
    if [[ -z "$RELEASE_FEED_PUBLIC_KEY" ]]; then
        echo "error: RELEASE_FEED_PUBLIC_KEY is missing" >&2
        return 1
    fi
    if made_up_key "$RELEASE_FEED_PUBLIC_KEY"; then
        echo "error: RELEASE_FEED_PUBLIC_KEY is a made-up key" >&2
        return 1
    fi
)

made_up_key() {
    /usr/bin/python3 -IB - "$1" <<'PY'
import base64
import sys

key = base64.b64decode(sys.argv[1])
sys.exit(0 if len(set(key)) < 16 or all(byte < 128 for byte in key) else 1)
PY
}

use_release_feed_key() {
    if shipping_build && [[ -z "${RECALL_FEED_PUBLIC_KEY+x}" ]]; then
        RECALL_FEED_PUBLIC_KEY="$RELEASE_FEED_PUBLIC_KEY"
    fi
}

adds_google_client() {
    if shipping_build && [[ "$RELEASE_GOOGLE_DRIVE" == off ]]; then
        return 1
    fi
    if [[ "${RECALL_GOOGLE_CLIENT_ID:-}" =~ ^[A-Za-z0-9._-]+$ && "${RECALL_GOOGLE_CLIENT_SECRET:-}" =~ ^[A-Za-z0-9._-]+$ ]]; then
        return 0
    fi
    if shipping_build; then
        echo "error: RELEASE_GOOGLE_DRIVE is on, but the Google client ID or secret is missing or has a character that doesn't belong there" >&2
        return 2
    fi
    return 1
}

write_google_client() {
    local plist="$1" name value
    for name in ID SECRET; do
        value="RECALL_GOOGLE_CLIENT_$name"
        value="${!value}"
        [[ $name == ID ]] && name=RecallGoogleClientID || name=RecallGoogleClientSecret
        if ! /usr/bin/plutil -insert "$name" -string "$value" "$plist" >/dev/null 2>&1 ||
            [[ "$(/usr/bin/plutil -extract "$name" raw -expect string "$plist" 2>/dev/null)" != "$value" ]]; then
            echo "error: $name wasn't saved in the app" >&2
            return 1
        fi
    done
}
