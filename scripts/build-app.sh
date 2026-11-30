#!/usr/bin/env bash
# Builds build/Recall.app: the menu bar app, the `recall` command, and the
# SQLCipher framework they both load, all code signed.
#
# Usage: scripts/build-app.sh
#
# Why signing matters here
# ------------------------
# macOS remembers permissions per program, and it recognises a program by its
# code signature, not by its file path:
#   - The Accessibility switch in System Settings is tied to the signature.
#   - The Keychain item that holds the database key lists which programs may
#     read it, again by signature.
# With a real certificate the signature says "this identifier, signed by this
# certificate", and that stays the same across rebuilds. Both grants survive
# every rebuild. With ad hoc signing the signature is a hash of the exact
# binary, so every rebuild looks like a new program: macOS asks for the
# Keychain password again and the Accessibility switch stops working.
#
# The app and the CLI are signed with the same certificate AND the same
# identifier, so the Keychain treats them as one program and neither one
# triggers a password prompt when it reads the key the other one created.
#
# Which certificate
# -----------------
# By default the script uses the first "Apple Development" identity in your
# login keychain. Xcode makes one for free when you sign in with an Apple ID
# (Xcode > Settings > Accounts). To pick another one, set RECALL_SIGN_IDENTITY
# to its name or SHA-1 hash. Set it to "-" to force ad hoc signing.

set -euo pipefail

BUNDLE_ID="io.github.harsha0912.recall"
ENTITLEMENTS="scripts/Recall.entitlements"

cd "$(dirname "$0")/.."
APP="build/Recall.app"
CONTENTS="$APP/Contents"

echo "==> Building release binaries"
swift build -c release --product RecallApp
swift build -c release --product recall
BIN="$(swift build -c release --show-bin-path)"
VERSION="$("$BIN/recall" version)"

echo "==> Assembling $APP (version $VERSION)"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Frameworks"
cp "$BIN/RecallApp" "$CONTENTS/MacOS/RecallApp"
# The CLI lives next to the app binary so both share one rpath and one
# signature setup. README.md shows how to put it on your PATH.
cp "$BIN/recall" "$CONTENTS/MacOS/recall"
# -R keeps the framework's internal symlinks (Versions/Current and friends).
cp -R "$BIN/SQLCipher.framework" "$CONTENTS/Frameworks/"

# SwiftPM resource bundles. The code SwiftPM generates looks for them at
# Recall.app/<name>.bundle or in .build, never in Contents/Resources, and a
# file at the bundle root breaks the signature. The ones we get today are not
# read at run time: swift-crypto's holds only a privacy manifest, and
# swift-transformers' holds fallback tokenizer settings that the pinned
# embedding models never need (they ship their own tokenizer_config.json).
# A new bundle stops the build so someone checks whether the app needs it.
#
# Our own Recall_RecallServer.bundle holds the search page (HTML, CSS and
# JavaScript), which the server does read at run time. It goes in
# Contents/Resources, where codesign seals it with the app, and
# SearchPageFiles.swift looks there (../Resources from Contents/MacOS)
# instead of using SwiftPM's lookup.
mkdir -p "$CONTENTS/Resources"
for bundle in "$BIN"/*.bundle; do
    [[ -e "$bundle" ]] || continue
    case "$(basename "$bundle")" in
        swift-crypto_Crypto.bundle | swift-crypto_CryptoExtras.bundle | \
            swift-transformers_Hub.bundle) ;;
        Recall_RecallServer.bundle)
            cp -R "$bundle" "$CONTENTS/Resources/"
            ;;
        *)
            echo "error: new resource bundle $(basename "$bundle"). Check whether"
            echo "Recall.app reads it at run time before shipping, then list it here."
            exit 1
            ;;
    esac
done

if [[ ! -d "$CONTENTS/Resources/Recall_RecallServer.bundle/SearchPage" ]]; then
    echo "error: the search page bundle is missing from $BIN."
    exit 1
fi

# SwiftPM's binaries look for SQLCipher next to themselves. Inside the app
# the framework sits in Contents/Frameworks, so add that to the search path.
for binary in "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall"; do
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$binary"
done

cat >"$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>
    <string>Recall</string>
    <key>CFBundleDisplayName</key>
    <string>Recall</string>
    <key>CFBundleExecutable</key>
    <string>RecallApp</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <!-- A menu bar app: no Dock icon, no app menu. -->
    <key>LSUIElement</key>
    <true/>
    <!-- The text macOS shows when Recall first asks for the microphone. -->
    <key>NSMicrophoneUsageDescription</key>
    <string>Recall records your microphone so you can search what was said. The audio and its transcript stay encrypted on this Mac.</string>
    <key>NSHumanReadableCopyright</key>
    <string>MIT License</string>
</dict>
</plist>
PLIST

echo "==> Choosing a signing identity"
IDENTITY="${RECALL_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    # Prints lines like:  1) 82EB...F154 "Apple Development: Name (TEAMID)"
    # We take the hash, so the certificate's name never ends up in a log.
    IDENTITY="$(security find-identity -v -p codesigning |
        awk '/"Apple Development/ { print $2; exit }')"
fi

if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
    IDENTITY="-"
    echo ""
    echo "!!! WARNING: no Apple Development certificate found. Signing ad hoc."
    echo "!!! macOS will treat every rebuild as a new app: the Keychain will ask"
    echo "!!! for your password, and you must turn the Accessibility switch off"
    echo "!!! and on again after each build. To fix it, open Xcode > Settings >"
    echo "!!! Accounts, sign in with your Apple ID, and click Manage Certificates"
    echo "!!! > + > Apple Development. Then run this script again."
    echo ""
else
    echo "Signing with identity $IDENTITY"
fi

# Signs one item. With a real certificate it also turns on the hardened
# runtime, which blocks code injection into a process that holds the
# Accessibility permission and the database key. The hardened runtime only
# loads libraries signed by the same team, which is why the framework gets
# re-signed with our certificate. Ad hoc signatures have no team, so the
# hardened runtime stays off for them.
sign() {
    if [[ "$IDENTITY" == "-" ]]; then
        codesign --force --timestamp=none --sign - "$@"
    else
        codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$@"
    fi
}

# Sign from the inside out: framework, then the CLI, then the bundle, whose
# signature covers everything inside it. The app and the CLI get the
# entitlements file: the app records the microphone, `recall audio record`
# does too for manual tests, and the hardened runtime blocks the microphone
# without com.apple.security.device.audio-input. Extended attributes (for
# example a quarantine flag) make codesign fail, so clear them first.
xattr -cr "$APP"
sign "$CONTENTS/Frameworks/SQLCipher.framework"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$CONTENTS/MacOS/recall"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Verifying"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "device.audio-input" ||
    { echo "error: the app is missing the microphone entitlement"; exit 1; }
echo ""
echo "Built $APP"
echo "Start it with: open $APP"
echo "CLI:           $CONTENTS/MacOS/recall status"
