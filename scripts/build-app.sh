#!/usr/bin/env bash

set -euo pipefail

BUNDLE_ID="io.github.harsha0912.recall"
ENTITLEMENTS="scripts/Recall.entitlements"

cd "$(dirname "$0")/.."
APP="build/Recall.app"
CONTENTS="$APP/Contents"

source scripts/lib/build-identity.sh
source scripts/lib/build-signing.sh
source scripts/release-values.sh
source scripts/lib/release-values.sh
check_release_values Sources/RecallCore/RecallVersion.swift
use_release_feed_key
check_release_inputs
SOURCE_REVISION="$(clean_source_revision || true)"
if shipping_build && [[ -z "$SOURCE_REVISION" ]]; then
    echo "error: a shipping build requires a clean source revision" >&2
    exit 1
fi

google_client=1
if [[ "${RECALL_VERIFICATION_ONLY-0}" != 1 ]]; then
    if [[ -z "${RECALL_GOOGLE_CLIENT_ID:-}" && -f google-oauth.env ]]; then
        eval "$(tr -d '\r' <google-oauth.env)"
    fi
    google_client=0
    adds_google_client || google_client=$?
    if [[ $google_client == 2 ]]; then
        exit 1
    fi
fi

echo "==> Building release binaries"
swift build -c release --product recall
swift build -c release --product RecallApp
BIN="$(swift build -c release --show-bin-path)"
VERSION="$("$BIN/recall" version)"

echo "==> Assembling $APP (version $VERSION)"
rm -rf "$APP"
if shipping_build; then
    trap '[[ $? == 0 ]] || rm -rf "$APP"' EXIT
fi
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Frameworks"
cp "$BIN/RecallApp" "$CONTENTS/MacOS/RecallApp"
cp "$BIN/recall" "$CONTENTS/MacOS/recall"
cp -R "$BIN/SQLCipher.framework" "$CONTENTS/Frameworks/"
embed_sparkle "$BIN" "$CONTENTS" "$CONTENTS/MacOS/RecallApp"
embed_swift_libraries "$CONTENTS" "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall"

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

scripts/search-page-dir.sh "$CONTENTS/Resources/Recall_RecallServer.bundle" >/dev/null

/usr/bin/python3 -IB scripts/collect-licenses.py --checkouts .build/checkouts --out "$CONTENTS/Resources/Licenses.txt"

echo "==> Drawing the app icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-app-icon.swift "$ICONSET"
iconutil --convert icns --output "$CONTENTS/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"
[[ -s "$CONTENTS/Resources/AppIcon.icns" ]] ||
    { echo "error: the app icon was not made"; exit 1; }

for binary in "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall"; do
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$binary"
done
forget_builder_folders "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall"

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
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>LSMinimumSystemVersion</key>
    <string>$RELEASE_MINIMUM_MACOS</string>
    <!-- A menu bar app: no Dock icon, no app menu. -->
    <key>LSUIElement</key>
    <true/>
    <!-- The text macOS shows when Recall first asks for the microphone. -->
    <key>NSMicrophoneUsageDescription</key>
    <string>Recall records what the microphone hears so you can search what was said. It’s saved encrypted on this Mac. AI apps you connect and backups you turn on can take copies elsewhere.</string>
    <key>NSCalendarsFullAccessUsageDescription</key>
    <string>When you choose Calendar suggestions, Recall checks events during a meeting for its title and invited names. You can enter them yourself instead.</string>
    <key>NSHumanReadableCopyright</key>
    <string>MIT License</string>
</dict>
</plist>
PLIST

case "${RECALL_VERIFICATION_ONLY-0}" in
    0) stamp_build_identity "$SOURCE_REVISION" "$BIN/recall" "$CONTENTS/Info.plist" ;;
    1) stamp_verification_identity "$SOURCE_REVISION" "$CONTENTS/Info.plist" ;;
    *) echo "error: RECALL_VERIFICATION_ONLY must be 0 or 1" >&2; exit 1 ;;
esac

if [[ "${RECALL_VERIFICATION_ONLY-0}" == 1 ]]; then
    echo "==> Skipping Drive configuration in the verification build"
else
    if [[ $google_client == 0 ]]; then
        echo "==> Adding the Google Drive sign-in client"
        write_google_client "$CONTENTS/Info.plist"
    else
        echo "==> No Google client set: this build cannot sign in to Google Drive"
    fi
fi

echo "==> Choosing a signing identity"
IDENTITY="${RECALL_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
    IDENTITY="$(development_identity)"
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
    echo "Signing with the chosen identity"
fi

stamp_update_channel "$SOURCE_REVISION" "$CONTENTS/Info.plist" "$IDENTITY" "${RECALL_VERIFICATION_ONLY-0}"
stamp_update_feed "$SOURCE_REVISION" "$CONTENTS/Info.plist" "$IDENTITY"
if shipping_build; then
    if [[ "$RECALL_FEED_PUBLIC_KEY" != "$RELEASE_FEED_PUBLIC_KEY" || -n "${RECALL_FEED_URL+x}" ]]; then
        echo "==> PRACTICE: this build doesn't use the release's update key and address"
    fi
    echo "==> Shipping build $VERSION for macOS $RELEASE_MINIMUM_MACOS or newer, Google Drive $RELEASE_GOOGLE_DRIVE"
    echo "==> Updates come from ${RECALL_FEED_URL-$RECALL_DEFAULT_FEED_URL}, update key $RECALL_FEED_PUBLIC_KEY"
fi

sign() {
    sign_code "$IDENTITY" "$@"
}

xattr -cr "$APP"
sign_sparkle "$IDENTITY" "$CONTENTS/Frameworks/Sparkle.framework"
sign "$CONTENTS/Frameworks/SQLCipher.framework"
sign_swift_libraries "$IDENTITY" "$CONTENTS/Frameworks"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$CONTENTS/MacOS/recall"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Verifying"
check_libraries "$CONTENTS" "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "device.audio-input" ||
    { echo "error: the app is missing the microphone entitlement"; exit 1; }
if shipping_build; then
    check_shipping_signatures "$CONTENTS" "$ENTITLEMENTS"
fi
echo ""
echo "Built $APP"
if [[ "${RECALL_VERIFICATION_ONLY-0}" == 1 ]]; then
    echo "Verification only. Preflight the signed bundle before isolated launch."
    exit 0
fi
if shipping_build; then
    echo "Shipping build. Notarize and staple it before publishing an update."
    exit 0
fi
echo "Start it with: open $APP"
echo "CLI:           $CONTENTS/MacOS/recall status"
