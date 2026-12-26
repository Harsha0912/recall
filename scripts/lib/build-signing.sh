#!/usr/bin/env bash

RECALL_DEFAULT_FEED_URL="https://github.com/Harsha0912/recall/releases/latest/download/appcast.xml"
RECALL_FEED_KEY_PATTERN='^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$'
RECALL_FEED_URL_PATTERN='^https://[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+(:[0-9]{1,5})?(/[A-Za-z0-9._~%+/-]*)?$'

shipping_build() {
    [[ "${RECALL_SHIPPING-0}" == 1 ]]
}

check_release_inputs() (
    local shipping="${RECALL_SHIPPING-0}" identity="${RECALL_SIGN_IDENTITY-}"
    local key="${RECALL_FEED_PUBLIC_KEY-}" url="${RECALL_FEED_URL-$RECALL_DEFAULT_FEED_URL}"
    export LC_ALL=C

    if [[ "$shipping" != 0 && "$shipping" != 1 ]]; then
        echo "error: RECALL_SHIPPING must be 0 or 1" >&2
        return 1
    fi
    if [[ "$shipping" == 0 ]]; then
        if [[ -n "${RECALL_FEED_URL+x}${RECALL_FEED_PUBLIC_KEY+x}" ]]; then
            echo "error: update feed inputs require RECALL_SHIPPING=1" >&2
            return 1
        fi
        return 0
    fi
    if [[ -z "$identity" || "$identity" == - ]]; then
        echo "error: a shipping build requires RECALL_SIGN_IDENTITY set to a Developer ID Application identity" >&2
        return 1
    fi
    if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
        echo "error: a shipping build requires RECALL_SIGN_IDENTITY to be the certificate's SHA-1, not its name" >&2
        return 1
    fi
    if [[ ! "$key" =~ $RECALL_FEED_KEY_PATTERN || "$key" =~ ^A{43}=$ ]]; then
        echo "error: invalid or missing RECALL_FEED_PUBLIC_KEY" >&2
        return 1
    fi
    if [[ ${#url} -gt 2048 || ! "$url" =~ $RECALL_FEED_URL_PATTERN ]]; then
        echo "error: RECALL_FEED_URL must be an https URL without credentials, query or fragment" >&2
        return 1
    fi
    if [[ "${RECALL_VERIFICATION_ONLY-0}" != 0 ]]; then
        echo "error: a shipping build cannot be verification only" >&2
        return 1
    fi
    if [[ -n "${RECALL_UPDATE_CHANNEL+x}${RECALL_UPDATE_REVIEW_KEY+x}${RECALL_UPDATE_SEQUENCE+x}" ]]; then
        echo "error: a shipping build cannot carry an attended update channel" >&2
        return 1
    fi
)

stamp_update_feed() (
    local revision="$1" plist="$2" signing_identity="$3"
    local url="${RECALL_FEED_URL-$RECALL_DEFAULT_FEED_URL}" key="${RECALL_FEED_PUBLIC_KEY-}"
    local stamped_revision schema staged
    export LC_ALL=C

    check_release_inputs || return 1
    shipping_build || return 0
    if [[ -z "$signing_identity" || "$signing_identity" == - ]]; then
        echo "error: a shipping build requires a Developer ID Application identity" >&2
        return 1
    fi
    if /usr/bin/plutil -extract RecallUpdateChannel raw "$plist" >/dev/null 2>&1 ||
        /usr/bin/plutil -extract RecallVerificationOnly raw "$plist" >/dev/null 2>&1; then
        echo "error: a shipping build cannot carry an attended update channel" >&2
        return 1
    fi
    stamped_revision="$(/usr/bin/plutil -extract RecallRevision raw -expect string "$plist" 2>/dev/null)" || stamped_revision=""
    schema="$(/usr/bin/plutil -extract RecallSchemaVersion raw -expect integer "$plist" 2>/dev/null)" || schema=""
    if [[ -z "$revision" || "$revision" != "$(clean_source_revision)" ||
        "$stamped_revision" != "$revision" || ! "$schema" =~ ^[1-9][0-9]*$ ]]; then
        echo "error: a shipping build requires a clean, stamped source revision" >&2
        return 1
    fi

    staged="$(mktemp "$plist.XXXXXX")" || return 1
    if cp -p "$plist" "$staged" &&
        /usr/bin/plutil -insert SUFeedURL -string "$url" "$staged" &&
        /usr/bin/plutil -insert SUPublicEDKey -string "$key" "$staged" &&
        /usr/bin/plutil -insert SUVerifyUpdateBeforeExtraction -bool true "$staged" &&
        /usr/bin/plutil -insert SURequireSignedFeed -bool true "$staged" &&
        /usr/bin/plutil -insert SUEnableAutomaticChecks -bool false "$staged" &&
        /usr/bin/plutil -insert SUAutomaticallyUpdate -bool false "$staged" &&
        /usr/bin/plutil -insert SUAllowsAutomaticUpdates -bool true "$staged" &&
        /usr/bin/plutil -insert SUEnableSystemProfiling -bool false "$staged" &&
        /usr/bin/plutil -insert SUScheduledCheckInterval -integer 86400 "$staged" &&
        /usr/bin/plutil -insert SUSignedFeedFailureExpirationInterval -integer 0 "$staged" &&
        /usr/bin/plutil -insert SUAllowsKeyRotationBeforeExtraction -bool false "$staged" &&
        /usr/bin/plutil -insert SUAllowsPackageUpdates -bool false "$staged"; then
        mv "$staged" "$plist"
    else
        rm -f "$staged"
        echo "error: could not add the update feed to Info.plist" >&2
        return 1
    fi
)

development_identity() {
    security find-identity -v -p codesigning |
        awk '/"Apple Development/ { print $2; exit }'
}

quiet_codesign() {
    local output known reason="" code=0
    output="$(LC_ALL=C codesign "$@" 2>&1)" || code=$?
    [[ $code == 0 ]] && return 0
    for known in "no identity found" "ambiguous" "unable to build chain" "errSecInternalComponent" \
        "User interaction is not allowed" "timestamp" "resource fork" "No space left on device"; do
        if [[ "$output" == *"$known"* ]]; then
            reason=": $known"
            break
        fi
    done
    echo "error: codesign could not sign $(basename "${*: -1}") (exit $code)$reason" >&2
    return "$code"
}

sign_code() {
    local identity="$1"
    shift
    if shipping_build; then
        if [[ -z "$identity" || "$identity" == - ]]; then
            echo "error: a shipping build cannot be signed ad hoc" >&2
            return 1
        fi
        quiet_codesign --force --timestamp --options runtime --sign "$identity" "$@"
    elif [[ "$identity" == - ]]; then
        quiet_codesign --force --timestamp=none --sign - "$@"
    else
        quiet_codesign --force --timestamp=none --options runtime --sign "$identity" "$@"
    fi
}

links_sparkle() {
    local linked
    linked="$(otool -L "$1" 2>/dev/null)" || return 1
    [[ "$linked" == *"@rpath/Sparkle.framework/"* ]]
}

embed_sparkle() {
    local bin="$1" contents="$2" app_binary="$3"
    local framework="$contents/Frameworks/Sparkle.framework"

    if [[ ! -d "$bin/Sparkle.framework" ]]; then
        if links_sparkle "$app_binary"; then
            echo "error: RecallApp links Sparkle, but Sparkle.framework is not in the build products" >&2
            return 1
        fi
        if shipping_build; then
            echo "error: a shipping build requires Sparkle.framework" >&2
            return 1
        fi
        return 0
    fi
    if shipping_build && ! links_sparkle "$app_binary"; then
        echo "error: a shipping build requires RecallApp to link Sparkle" >&2
        return 1
    fi

    rm -rf "$framework"
    ditto "$bin/Sparkle.framework" "$framework" || return 1
    rm -rf "$framework/Versions/B/XPCServices"
    if [[ -L "$framework/XPCServices" ]]; then
        rm -f "$framework/XPCServices"
    fi
    if [[ ! -f "$framework/Versions/B/Autoupdate" || ! -x "$framework/Versions/B/Autoupdate" ||
        ! -d "$framework/Versions/B/Updater.app" || -L "$framework/Versions/B/Updater.app" ]]; then
        echo "error: Sparkle.framework is missing Autoupdate or Updater.app" >&2
        return 1
    fi
}

swift_libraries() {
    local linked
    linked="$(otool -L "$1" 2>/dev/null)" || return 1
    sed -n 's|^[[:space:]]*@rpath/\(libswift[A-Za-z0-9_]*\.dylib\) .*|\1|p' <<<"$linked"
}

builder_folders() {
    local commands
    commands="$(otool -l "$1" 2>/dev/null)" || return 1
    sed -n -e '/^[[:space:]]*path \/usr\/lib\//d' \
        -e 's|^[[:space:]]*path \(/.*\) (offset [0-9]*)$|\1|p' <<<"$commands"
}

embed_swift_libraries() {
    local contents="$1" binary libraries folders library folder source target
    shift
    for binary in "$@"; do
        libraries="$(swift_libraries "$binary")" && folders="$(builder_folders "$binary")" || {
            echo "error: could not read which libraries $(basename "$binary") needs" >&2
            return 1
        }
        while IFS= read -r library; do
            [[ -n "$library" ]] || continue
            target="$contents/Frameworks/$library"
            [[ ! -f "$target" ]] || continue
            source=""
            while IFS= read -r folder; do
                if [[ -n "$folder" && -f "$folder/$library" ]]; then
                    source="$folder/$library"
                    break
                fi
            done <<<"$folders"
            if [[ -z "$source" ]]; then
                echo "error: $(basename "$binary") needs $library, but the toolchain doesn't have it" >&2
                return 1
            fi
            lipo -thin arm64 -output "$target" "$source" || return 1
        done <<<"$libraries"
    done
}

forget_builder_folders() {
    local binary folders folder
    for binary in "$@"; do
        folders="$(builder_folders "$binary")" || {
            echo "error: could not read where $(basename "$binary") looks for libraries" >&2
            return 1
        }
        while IFS= read -r folder; do
            [[ -n "$folder" ]] || continue
            install_name_tool -delete_rpath "$folder" "$binary" || return 1
        done <<<"$folders"
    done
}

check_libraries() {
    local contents="$1" binary linked folders library
    shift
    for binary in "$@"; do
        linked="$(otool -L "$binary" 2>/dev/null)" && folders="$(builder_folders "$binary")" || {
            echo "error: could not read which libraries $(basename "$binary") needs" >&2
            return 1
        }
        if [[ -n "$folders" ]]; then
            echo "error: $(basename "$binary") still looks for libraries on the Mac that built it" >&2
            return 1
        fi
        while IFS= read -r library; do
            [[ -n "$library" ]] || continue
            if [[ ! -f "$contents/Frameworks/$library" ]]; then
                echo "error: $(basename "$binary") needs $library, but the app doesn't have it" >&2
                return 1
            fi
        done < <(sed -n 's|^[[:space:]]*@rpath/\(.*\) (compatibility version .*|\1|p' <<<"$linked")
    done
}

sign_swift_libraries() {
    local identity="$1" library
    for library in "$2"/libswift*.dylib; do
        [[ -f "$library" ]] || continue
        sign_code "$identity" "$library" || return 1
    done
}

sign_sparkle() {
    local identity="$1" framework="$2"
    [[ -d "$framework" ]] || return 0
    sign_code "$identity" --identifier org.sparkle-project.Sparkle.Autoupdate \
        "$framework/Versions/B/Autoupdate" &&
        sign_code "$identity" "$framework/Versions/B/Updater.app" &&
        sign_code "$identity" "$framework"
}

same_entitlements() {
    /usr/bin/python3 -IB - "$1" "$2" <<'PY'
import plistlib
import sys


def load(path):
    with open(path, "rb") as file:
        data = file.read()
    if not data.strip():
        return {}
    value = plistlib.loads(data)
    if not isinstance(value, dict):
        raise SystemExit(1)
    return value


sys.exit(0 if load(sys.argv[1]) == load(sys.argv[2]) else 1)
PY
}

check_shipping_signature() (
    local path="$1" entitlements="$2" name details team actual
    export LC_ALL=C
    name="$(basename "$path")"

    details="$(codesign -d --verbose=4 "$path" 2>&1)" || {
        echo "error: $name has no readable signature" >&2
        return 1
    }
    if [[ "$(grep -m 1 '^Authority=' <<<"$details")" != "Authority=Developer ID Application: "* ]] ||
        ! grep -qx 'Authority=Developer ID Certification Authority' <<<"$details" ||
        ! grep -qx 'Authority=Apple Root CA' <<<"$details"; then
        echo "error: $name is not signed with a Developer ID Application identity" >&2
        return 1
    fi
    if ! grep -q '^Timestamp=' <<<"$details" ||
        grep -q '^Signed Time=' <<<"$details"; then
        echo "error: $name has no secure timestamp" >&2
        return 1
    fi
    if ! grep -Eq '^CodeDirectory .* flags=0x[0-9a-f]+\(([a-z-]+,)*runtime(,[a-z-]+)*\)' <<<"$details" ||
        grep -Eq '^CodeDirectory .* flags=0x[0-9a-f]+\([^)]*(adhoc|linker-signed)' <<<"$details"; then
        echo "error: $name does not use the hardened runtime" >&2
        return 1
    fi
    team="$(sed -n 's/^TeamIdentifier=//p' <<<"$details")"
    if [[ ! "$team" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "error: $name has no team identifier" >&2
        return 1
    fi

    actual="$(mktemp)" || return 1
    if ! codesign -d --entitlements - --xml "$path" >"$actual" 2>/dev/null ||
        ! same_entitlements "$actual" "$entitlements" 2>/dev/null; then
        rm -f "$actual"
        echo "error: $name has unexpected entitlements" >&2
        return 1
    fi
    rm -f "$actual"
    printf '%s\n' "$team"
)

check_shipping_signatures() (
    local contents="$1" entitlements="$2" teams team item
    local sparkle="$contents/Frameworks/Sparkle.framework"
    local items=(
        "$sparkle/Versions/B/Autoupdate|/dev/null"
        "$sparkle/Versions/B/Updater.app|/dev/null"
        "$sparkle|/dev/null"
        "$contents/Frameworks/SQLCipher.framework|/dev/null"
        "$contents/MacOS/recall|$entitlements"
        "$(dirname "$contents")|$entitlements"
    )
    for item in "$contents"/Frameworks/libswift*.dylib; do
        [[ ! -f "$item" ]] || items+=("$item|/dev/null")
    done
    teams=""
    for item in "${items[@]}"; do
        team="$(check_shipping_signature "${item%|*}" "${item##*|}")" || return 1
        teams="$teams$team"$'\n'
    done
    if [[ "$(printf '%s' "$teams" | sort -u | wc -l | tr -d ' ')" != 1 ]]; then
        echo "error: the bundle is signed by more than one team" >&2
        return 1
    fi
)
