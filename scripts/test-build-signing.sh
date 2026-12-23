#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
source scripts/lib/build-identity.sh
source scripts/lib/build-signing.sh
entitlements="$PWD/scripts/Recall.entitlements"
scripts="$PWD/scripts"
fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT
cd "$fixture"
export HOME="$fixture"
unset RECALL_SHIPPING RECALL_FEED_URL RECALL_FEED_PUBLIC_KEY RECALL_SIGN_IDENTITY RECALL_VERIFICATION_ONLY \
    RECALL_UPDATE_CHANNEL RECALL_UPDATE_REVIEW_KEY RECALL_UPDATE_SEQUENCE

mkdir .git
head_sha=0123456789abcdef0123456789abcdef01234567
fixture_changes=""

git() {
    case "$1" in
        ls-files) return 0 ;;
        rev-parse) printf '%s\n' "$head_sha" ;;
        status) printf '%s\n' "$fixture_changes" ;;
        *) return 1 ;;
    esac
}

fixture_cli() {
    [[ "$*" == "version --schema" ]] || return 1
    printf '17\n'
}

fail() {
    echo "$*" >&2
    exit 1
}

expect_refusal() {
    local message="$1"
    shift
    if "$@" >Refusal.log 2>&1; then
        fail "Accepted: $message"
    fi
    [[ "$(cat Refusal.log)" == "error: $message" ]] || fail "Unexpected refusal for '$message': $(cat Refusal.log)"
}

feed_key="$(/usr/bin/python3 -c 'import base64; print(base64.b64encode(bytes(range(1, 33))).decode())')"
review_key="$(/usr/bin/python3 -c 'import base64; print(base64.b64encode(bytes([1]) * 32).decode())')"
zero_key="$(printf '%043d=' 0 | tr 0 A)"
identity=00112233445566778899AABBCCDDEEFF00112233
signer_name="Sample Q. Signer"
revision="$(clean_source_revision)"

check_release_inputs
RECALL_SHIPPING=0 check_release_inputs
RECALL_FEED_PUBLIC_KEY="$feed_key" expect_refusal "update feed inputs require RECALL_SHIPPING=1" check_release_inputs
RECALL_FEED_URL="$RECALL_DEFAULT_FEED_URL" expect_refusal "update feed inputs require RECALL_SHIPPING=1" check_release_inputs
RECALL_SHIPPING=0 RECALL_FEED_URL="" expect_refusal "update feed inputs require RECALL_SHIPPING=1" check_release_inputs
for shipping in yes 2 "" " 1"; do
    RECALL_SHIPPING="$shipping" expect_refusal "RECALL_SHIPPING must be 0 or 1" check_release_inputs
done

export RECALL_SHIPPING=1
expect_refusal "a shipping build requires RECALL_SIGN_IDENTITY set to a Developer ID Application identity" check_release_inputs
RECALL_SIGN_IDENTITY=- RECALL_FEED_PUBLIC_KEY="$feed_key" \
    expect_refusal "a shipping build requires RECALL_SIGN_IDENTITY set to a Developer ID Application identity" check_release_inputs
export RECALL_SIGN_IDENTITY="$identity"
for named in "Developer ID Application: $signer_name (ABCDE12345)" "${identity%?}" "${identity}0"; do
    RECALL_SIGN_IDENTITY="$named" \
        expect_refusal "a shipping build requires RECALL_SIGN_IDENTITY to be the certificate's SHA-1, not its name" check_release_inputs
done
expect_refusal "invalid or missing RECALL_FEED_PUBLIC_KEY" check_release_inputs
for invalid_key in "" "$zero_key" "${feed_key%=}" "${feed_key%??}B=" "${feed_key}=" "AQ==" $'\n'"$feed_key" "$feed_key"$'\n'; do
    RECALL_FEED_PUBLIC_KEY="$invalid_key" expect_refusal "invalid or missing RECALL_FEED_PUBLIC_KEY" check_release_inputs
done
export RECALL_FEED_PUBLIC_KEY="$feed_key"
check_release_inputs
RECALL_FEED_URL="https://updates.example.org/recall/appcast.xml" check_release_inputs
RECALL_FEED_URL="https://updates.example.org:8443/appcast.xml" check_release_inputs
for invalid_url in "" "http://github.com/appcast.xml" "https://user@github.com/appcast.xml" \
    "https://github.com/appcast.xml?channel=beta" "https://github.com/appcast.xml#beta" \
    "https://github.com/app cast.xml" $'https://github.com/appcast.xml\n' "https://github.com:123456/appcast.xml" \
    "https://localhost/appcast.xml" "https://-github.com/appcast.xml" "file:///tmp/appcast.xml" \
    "https://github.com/$(printf '%2048d' 1 | tr ' ' a)"; do
    RECALL_FEED_URL="$invalid_url" \
        expect_refusal "RECALL_FEED_URL must be an https URL without credentials, query or fragment" check_release_inputs
done
RECALL_VERIFICATION_ONLY=1 expect_refusal "a shipping build cannot be verification only" check_release_inputs
for variable in RECALL_UPDATE_CHANNEL RECALL_UPDATE_REVIEW_KEY RECALL_UPDATE_SEQUENCE; do
    (
        export "$variable=$review_key"
        expect_refusal "a shipping build cannot carry an attended update channel" check_release_inputs
    )
done

(
    unset RECALL_SHIPPING RECALL_FEED_PUBLIC_KEY
    plutil -create xml1 Internal.plist
    stamp_build_identity "$revision" fixture_cli Internal.plist
    cp Internal.plist Expected.plist
    stamp_update_feed "$revision" Internal.plist "$identity"
    stamp_update_feed "$revision" Internal.plist -
    stamp_update_feed "" Internal.plist ""
    cmp Internal.plist Expected.plist
)

plist=Shipping.plist
expect_unchanged_refusal() {
    cp "$plist" Expected.plist
    expect_refusal "$@"
    cmp "$plist" Expected.plist
}
plutil -create xml1 "$plist"
expect_unchanged_refusal "a shipping build requires a clean, stamped source revision" stamp_update_feed "$revision" "$plist" "$identity"
stamp_build_identity "$revision" fixture_cli "$plist"
expect_unchanged_refusal "a shipping build requires a Developer ID Application identity" stamp_update_feed "$revision" "$plist" -
expect_unchanged_refusal "a shipping build requires a Developer ID Application identity" stamp_update_feed "$revision" "$plist" ""
expect_unchanged_refusal "a shipping build requires a clean, stamped source revision" stamp_update_feed "" "$plist" "$identity"
fixture_changes=" M Package.swift"
expect_unchanged_refusal "a shipping build requires a clean, stamped source revision" stamp_update_feed "$revision" "$plist" "$identity"
fixture_changes=""
head_sha=abcdef0123456789abcdef0123456789abcdef01
expect_unchanged_refusal "a shipping build requires a clean, stamped source revision" stamp_update_feed "$revision" "$plist" "$identity"
head_sha=0123456789abcdef0123456789abcdef01234567
for marker in RecallUpdateChannel RecallVerificationOnly; do
    plutil -insert "$marker" -string fixture "$plist"
    expect_unchanged_refusal "a shipping build cannot carry an attended update channel" stamp_update_feed "$revision" "$plist" "$identity"
    plutil -remove "$marker" "$plist"
done
RECALL_FEED_PUBLIC_KEY="$zero_key" \
    expect_unchanged_refusal "invalid or missing RECALL_FEED_PUBLIC_KEY" stamp_update_feed "$revision" "$plist" "$identity"

chmod 644 "$plist"
stamp_update_feed "$revision" "$plist" "$identity"
[[ "$(stat -f %Lp "$plist")" == 644 ]] || fail "Changed the Info.plist mode"
FEED_KEY="$feed_key" FEED_URL="$RECALL_DEFAULT_FEED_URL" /usr/bin/python3 - <<'PY'
import os
import plistlib

with open("Shipping.plist", "rb") as file:
    assert plistlib.load(file) == {
        "RecallRevision": "0123456789abcdef0123456789abcdef01234567",
        "RecallSchemaVersion": 17,
        "SUFeedURL": os.environ["FEED_URL"],
        "SUPublicEDKey": os.environ["FEED_KEY"],
        "SUVerifyUpdateBeforeExtraction": True,
        "SURequireSignedFeed": True,
        "SUEnableAutomaticChecks": False,
        "SUAutomaticallyUpdate": False,
        "SUAllowsAutomaticUpdates": True,
        "SUEnableSystemProfiling": False,
        "SUScheduledCheckInterval": 86400,
        "SUSignedFeedFailureExpirationInterval": 0,
        "SUAllowsKeyRotationBeforeExtraction": False,
        "SUAllowsPackageUpdates": False,
    }
PY
[[ "$(plutil -extract SUSignedFeedFailureExpirationInterval raw -expect integer "$plist")" == 0 ]] ||
    fail "Signed feed failures must never expire"
cp "$plist" Expected.plist
if stamp_update_feed "$revision" "$plist" "$identity" >Refusal.log 2>&1; then
    fail "Stamped the update feed twice"
fi
grep -qx "error: could not add the update feed to Info.plist" Refusal.log
cmp "$plist" Expected.plist
[[ -z "$(find . -name 'Shipping.plist.*' -print)" ]] || fail "Left a staged Info.plist behind"
plutil -create xml1 "$plist"
stamp_build_identity "$revision" fixture_cli "$plist"
RECALL_FEED_URL="https://updates.example.org/recall/appcast.xml" stamp_update_feed "$revision" "$plist" "$identity"
[[ "$(plutil -extract SUFeedURL raw -expect string "$plist")" == "https://updates.example.org/recall/appcast.xml" ]]

codesign_calls=()
codesign() {
    printf '%s\n' "$*" >>codesign.calls
    printf 'Warning: unable to build chain to self-signed root for signer "%s"\n' "$signer_name" >&2
    return "${codesign_exit-0}"
}
expect_codesign() {
    local calls=""
    [[ ! -f codesign.calls ]] || calls="$(paste -sd ' ' codesign.calls)"
    [[ "$calls" == "$1" ]] || fail "Unexpected codesign call: $calls"
    rm -f codesign.calls
}
sign_code "$identity" --identifier example Item
expect_codesign "--force --timestamp --options runtime --sign $identity --identifier example Item"
expect_refusal "a shipping build cannot be signed ad hoc" sign_code - Item
expect_refusal "a shipping build cannot be signed ad hoc" sign_code "" Item
printed="$(sign_code "$identity" Item 2>&1)" && [[ -z "$printed" ]] || fail "Signing printed something"
if printed="$(codesign_exit=3 sign_code "$identity" Folder/Item 2>&1)"; then
    fail "Accepted a failed signature"
fi
[[ "$printed" == "error: codesign could not sign Item (exit 3): unable to build chain" ]] ||
    fail "A failed signature did not give the fixed message"
rm -f codesign.calls
(
    unset RECALL_SHIPPING
    sign_code - Item
    expect_codesign "--force --timestamp=none --sign - Item"
    sign_code "$identity" Item
    expect_codesign "--force --timestamp=none --options runtime --sign $identity Item"
)

linked_frameworks="@rpath/SQLCipher.framework/Versions/A/SQLCipher"
otool() {
    [[ "$1" == -L ]] || return 1
    printf '%s:\n\t%s (compatibility version 1.0.0)\n' "$2" "$linked_frameworks"
}

linked_frameworks="@rpath/Sparkle.framework/Versions/B/Sparkle"
otool() {
    [[ "$1" == -L ]] || return 1
    printf '%s:\n\t%s (compatibility version 1.0.0)\n' "$2" "$linked_frameworks"
    local line
    for line in $(seq 1 4000); do
        printf '\t/usr/lib/libsynthetic%s.dylib (compatibility version 1.0.0)\n' "$line"
    done
}
for _ in 1 2 3 4 5; do
    links_sparkle Bundle/Contents/MacOS/RecallApp || fail "Missed Sparkle in a long library list"
done
otool() {
    printf '\t@rpath/Sparkle.framework/Versions/B/Sparkle\n'
    return 1
}
if links_sparkle Bundle/Contents/MacOS/RecallApp; then
    fail "Trusted a failed otool"
fi
otool() {
    [[ "$1" == -L ]] || return 1
    printf '%s:\n\t%s (compatibility version 1.0.0)\n' "$2" "$linked_frameworks"
}
linked_frameworks="@rpath/SQLCipher.framework/Versions/A/SQLCipher"

make_sparkle() {
    local framework="$1/Sparkle.framework"
    mkdir -p "$framework/Versions/B/XPCServices/Installer.xpc/Contents" \
        "$framework/Versions/B/Updater.app/Contents/MacOS" "$framework/Versions/B/Resources"
    printf 'synthetic' >"$framework/Versions/B/Sparkle"
    printf 'synthetic' >"$framework/Versions/B/Autoupdate"
    chmod 755 "$framework/Versions/B/Autoupdate"
    ln -s B "$framework/Versions/Current"
    ln -s Versions/Current/Sparkle "$framework/Sparkle"
    ln -s Versions/Current/Autoupdate "$framework/Autoupdate"
    ln -s Versions/Current/Updater.app "$framework/Updater.app"
    ln -s Versions/Current/XPCServices "$framework/XPCServices"
    ln -s Versions/Current/Resources "$framework/Resources"
}

mkdir -p Products Bundle/Contents/Frameworks Bundle/Contents/MacOS
expect_refusal "a shipping build requires Sparkle.framework" embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
linked_frameworks="@rpath/Sparkle.framework/Versions/B/Sparkle"
expect_refusal "RecallApp links Sparkle, but Sparkle.framework is not in the build products" \
    embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
(
    unset RECALL_SHIPPING
    expect_refusal "RecallApp links Sparkle, but Sparkle.framework is not in the build products" \
        embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
    linked_frameworks="@rpath/SQLCipher.framework/Versions/A/SQLCipher"
    embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
    [[ ! -e Bundle/Contents/Frameworks/Sparkle.framework ]]
)

make_sparkle Products
linked_frameworks="@rpath/SQLCipher.framework/Versions/A/SQLCipher"
expect_refusal "a shipping build requires RecallApp to link Sparkle" embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
linked_frameworks="@rpath/Sparkle.framework/Versions/B/Sparkle"
embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
embedded=Bundle/Contents/Frameworks/Sparkle.framework
[[ ! -e "$embedded/Versions/B/XPCServices" && ! -L "$embedded/XPCServices" ]] || fail "Kept Sparkle's XPC services"
[[ -x "$embedded/Versions/B/Autoupdate" && -d "$embedded/Versions/B/Updater.app" ]] || fail "Lost Sparkle's helpers"
[[ "$(readlink "$embedded/Versions/Current")" == B && -L "$embedded/Autoupdate" ]] || fail "Lost Sparkle's links"
[[ -d Products/Sparkle.framework/Versions/B/XPCServices ]] || fail "Changed the build products"
(
    unset RECALL_SHIPPING
    embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp
    [[ -x "$embedded/Versions/B/Autoupdate" && ! -e "$embedded/Versions/B/XPCServices" ]]
)
rm Products/Sparkle.framework/Versions/B/Autoupdate
expect_refusal "Sparkle.framework is missing Autoupdate or Updater.app" embed_sparkle Products Bundle/Contents Bundle/Contents/MacOS/RecallApp

sign_sparkle "$identity" "$embedded"
expect_codesign "--force --timestamp --options runtime --sign $identity --identifier org.sparkle-project.Sparkle.Autoupdate $embedded/Versions/B/Autoupdate --force --timestamp --options runtime --sign $identity $embedded/Versions/B/Updater.app --force --timestamp --options runtime --sign $identity $embedded"
sign_sparkle "$identity" Bundle/Contents/Frameworks/Missing.framework
expect_codesign ""

mkdir -p "Tool chain/usr/lib/swift-6.2/macosx" Swift/Contents/Frameworks
toolchain="$fixture/Tool chain/usr/lib/swift-6.2/macosx"
swift_line="@rpath/libswiftCompatibilitySpan.dylib (compatibility version 0.0.0, current version 0.0.0)"
otool() {
    case "$1" in
        -L) printf '%s:\n\t/usr/lib/swift/libswiftCore.dylib (compatibility version 1.0.0)\n\t%s\n' "$2" "$swift_line" ;;
        -l)
            printf '         path /usr/lib/swift (offset 12)\n         path @loader_path (offset 12)\n'
            [[ -z "$toolchain" ]] || printf '         path %s (offset 12)\n' "$toolchain"
            ;;
        *) return 1 ;;
    esac
}
lipo() {
    [[ "$1 $2 $3" == "-thin arm64 -output" ]] || return 1
    cp "$5" "$4"
}
swift_library=Swift/Contents/Frameworks/libswiftCompatibilitySpan.dylib
expect_refusal "RecallApp needs libswiftCompatibilitySpan.dylib, but the toolchain doesn't have it" \
    embed_swift_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
printf 'synthetic' >"$toolchain/libswiftCompatibilitySpan.dylib"
for swift_line in "$swift_line" "${swift_line/%)/, weak)}"; do
    rm -f "$swift_library"
    embed_swift_libraries Swift/Contents Swift/Contents/MacOS/RecallApp Swift/Contents/MacOS/recall
    [[ "$(cat "$swift_library")" == synthetic ]] || fail "Left out a Swift library the app needs"
done
[[ "$(ls Swift/Contents/Frameworks)" == libswiftCompatibilitySpan.dylib ]] || fail "Added a library macOS has"
sign_swift_libraries "$identity" Swift/Contents/Frameworks
expect_codesign "--force --timestamp --options runtime --sign $identity $swift_library"
expect_refusal "RecallApp still looks for libraries on the Mac that built it" \
    check_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
install_name_tool() {
    printf '%s\n' "$*" >>rpath.calls
}
forget_builder_folders Swift/Contents/MacOS/RecallApp Swift/Contents/MacOS/recall
[[ "$(cat rpath.calls)" == "-delete_rpath $toolchain Swift/Contents/MacOS/RecallApp
-delete_rpath $toolchain Swift/Contents/MacOS/recall" ]] || fail "Kept a path into the toolchain, or removed another"
unset -f install_name_tool
toolchain=""
check_libraries Swift/Contents Swift/Contents/MacOS/RecallApp Swift/Contents/MacOS/recall
rm "$swift_library"
expect_refusal "RecallApp needs libswiftCompatibilitySpan.dylib, but the app doesn't have it" \
    check_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
sign_swift_libraries "$identity" Swift/Contents/Frameworks
expect_codesign ""
swift_line="@rpath/SQLCipher.framework/Versions/A/SQLCipher (compatibility version 1.0.0)"
embed_swift_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
[[ -z "$(ls Swift/Contents/Frameworks)" ]] || fail "Added a Swift library nobody needs"
expect_refusal "RecallApp needs SQLCipher.framework/Versions/A/SQLCipher, but the app doesn't have it" \
    check_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
otool() { return 1; }
expect_refusal "could not read which libraries RecallApp needs" \
    embed_swift_libraries Swift/Contents Swift/Contents/MacOS/RecallApp
unset -f lipo

signature_details() {
    printf '%s\n' \
        "Executable=$1" \
        "Identifier=io.github.harsha0912.recall" \
        "Format=Mach-O thin (arm64)" \
        "CodeDirectory v=20500 size=1234 flags=${flags:-0x10000(runtime)} hashes=30+7 location=embedded" \
        "Signature size=9000" \
        "${leaf_authority:-Authority=Developer ID Application: Example Developer (ABCDE12345)}" \
        "Authority=Developer ID Certification Authority" \
        "${root_authority:-Authority=Apple Root CA}" \
        "${time_line:-Timestamp=Dec 18, 2026 at 10:00:00 PM}" \
        "TeamIdentifier=${team_identifier:-ABCDE12345}"
}
app_entitlements="$(cat "$entitlements")"
codesign() {
    local path="${*: -1}"
    if [[ "$*" == "-d --entitlements - --xml "* ]]; then
        case "$path" in
            */MacOS/recall | Bundle) printf '%s' "${signed_entitlements-$app_entitlements}" ;;
            *) printf '%s' "${helper_entitlements-}" ;;
        esac
        return 0
    fi
    [[ "$*" == "-d --verbose=4 "* ]] || return 1
    if [[ "$path" == */"${other_item:-SQLCipher.framework}" && -n "${other_team-}" ]]; then
        team_identifier="$other_team" signature_details "$path" >&2
    else
        signature_details "$path" >&2
    fi
}

mkdir -p Bundle/Contents/Frameworks/SQLCipher.framework
printf 'synthetic' >Bundle/Contents/MacOS/recall
[[ "$(check_shipping_signature Bundle/Contents/MacOS/recall "$entitlements")" == ABCDE12345 ]]
check_shipping_signatures Bundle/Contents "$entitlements" >/dev/null

expect_signature_refusal() {
    expect_refusal "$1" check_shipping_signatures Bundle/Contents "$entitlements"
}
leaf_authority="Authority=Apple Development: Example Developer (ABCDE12345)" \
    expect_signature_refusal "Autoupdate is not signed with a Developer ID Application identity"
root_authority="Authority=Example Root" \
    expect_signature_refusal "Autoupdate is not signed with a Developer ID Application identity"
time_line="Signed Time=Dec 18, 2026 at 10:00:00 PM" expect_signature_refusal "Autoupdate has no secure timestamp"
time_line="Info.plist=not bound" expect_signature_refusal "Autoupdate has no secure timestamp"
for invalid_flags in "0x0(none)" "0x2(adhoc)" "0x10002(adhoc,runtime)" "0x20000(linker-signed)" "0x10000(runtimes)"; do
    flags="$invalid_flags" expect_signature_refusal "Autoupdate does not use the hardened runtime"
done
flags="0x10200(kill,runtime)" check_shipping_signatures Bundle/Contents "$entitlements" >/dev/null
printf 'synthetic' >Bundle/Contents/Frameworks/libswiftSample.dylib
check_shipping_signatures Bundle/Contents "$entitlements" >/dev/null
other_item=libswiftSample.dylib other_team=ZYXWV98765 \
    expect_signature_refusal "the bundle is signed by more than one team"
rm Bundle/Contents/Frameworks/libswiftSample.dylib
team_identifier="not set" expect_signature_refusal "Autoupdate has no team identifier"
other_team=FGHIJ67890 expect_signature_refusal "the bundle is signed by more than one team"
helper_entitlements="$app_entitlements" expect_signature_refusal "Autoupdate has unexpected entitlements"
signed_entitlements="" expect_signature_refusal "recall has unexpected entitlements"
signed_entitlements="${app_entitlements/<\/dict>/<key>com.apple.security.get-task-allow</key><true/></dict>}" \
    expect_signature_refusal "recall has unexpected entitlements"
signed_entitlements="not a plist" expect_signature_refusal "recall has unexpected entitlements"
codesign() {
    return 1
}
expect_signature_refusal "Autoupdate has no readable signature"

security() {
    [[ "$*" == "find-identity -v -p codesigning" ]] || return 1
    printf '%s\n' "${identities[@]}"
}
identities=(
    "  1) 1111111111111111111111111111111111111111 \"Developer ID Application: $signer_name (ABCDE12345)\""
    "  2) 2222222222222222222222222222222222222222 \"Apple Development: $signer_name (ABCDE12345)\""
    "     2 valid identities found"
)
[[ "$(development_identity)" == 2222222222222222222222222222222222222222 ]] ||
    fail "A development build did not choose the development identity"
identities=("${identities[0]}" "     1 valid identities found")
[[ -z "$(development_identity)" ]] || fail "A development build chose the Developer ID identity by itself"

if grep -nE '^[^#]*(echo|printf)[^#]*\$\{?(IDENTITY|RECALL_SIGN_IDENTITY|identity)\b' "$scripts/build-app.sh" "$scripts/lib/build-signing.sh"; then
    fail "A build script prints the signing identity"
fi

echo "Build signing checks passed"
