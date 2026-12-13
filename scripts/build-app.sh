#!/usr/bin/env bash

set -euo pipefail

BUNDLE_ID="io.github.harsha0912.recall"
ENTITLEMENTS="scripts/Recall.entitlements"

cd "$(dirname "$0")/.."
APP="build/Recall.app"
CONTENTS="$APP/Contents"

source scripts/lib/build-identity.sh
SOURCE_REVISION="$(clean_source_revision || true)"

echo "==> Building release binaries"
swift build -c release --product recall-digest-worker
swift build -c release --product RecallApp
swift build -c release --product recall
BIN="$(swift build -c release --show-bin-path)"
VERSION="$("$BIN/recall" version)"

echo "==> Assembling $APP (version $VERSION)"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Frameworks"
cp "$BIN/RecallApp" "$CONTENTS/MacOS/RecallApp"
cp "$BIN/recall" "$CONTENTS/MacOS/recall"
cp "$BIN/recall-digest-worker" "$CONTENTS/MacOS/recall-digest-worker"
cp -R "$BIN/SQLCipher.framework" "$CONTENTS/Frameworks/"
LLAMA_FRAMEWORK="$BIN/llama.framework"
if [[ ! -d "$LLAMA_FRAMEWORK" ]]; then
    LLAMA_FRAMEWORK="$(find .build/artifacts -path '*/llama.xcframework/macos-*/llama.framework' \
        -maxdepth 6 | head -1)"
fi
[[ -d "$LLAMA_FRAMEWORK" ]] || { echo "error: llama.framework was not found"; exit 1; }
cp -R "$LLAMA_FRAMEWORK" "$CONTENTS/Frameworks/"
LLAMA="$CONTENTS/Frameworks/llama.framework/Versions/A/llama"
[[ -f "$LLAMA" && ! -L "$LLAMA" ]] || LLAMA="$CONTENTS/Frameworks/llama.framework/llama"
[[ -f "$LLAMA" ]] || { echo "error: no llama binary inside llama.framework"; exit 1; }
LLAMA_ARCHS="$(lipo -archs "$LLAMA")"
case " $LLAMA_ARCHS " in
    *" arm64 "*) ;;
    *) echo "error: llama.framework has no arm64 code ($LLAMA_ARCHS)"; exit 1 ;;
esac
if [[ "$LLAMA_ARCHS" != "arm64" ]]; then
    lipo "$LLAMA" -thin arm64 -output "$LLAMA.arm64"
    mv "$LLAMA.arm64" "$LLAMA"
fi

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

echo "==> Drawing the app icon"
ICONSET="$(mktemp -d)/AppIcon.iconset"
swift scripts/make-app-icon.swift "$ICONSET"
iconutil --convert icns --output "$CONTENTS/Resources/AppIcon.icns" "$ICONSET"
rm -rf "$(dirname "$ICONSET")"
[[ -s "$CONTENTS/Resources/AppIcon.icns" ]] ||
    { echo "error: the app icon was not made"; exit 1; }

for binary in "$CONTENTS/MacOS/RecallApp" "$CONTENTS/MacOS/recall" \
    "$CONTENTS/MacOS/recall-digest-worker"; do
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
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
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

case "${RECALL_VERIFICATION_ONLY-0}" in
    0) stamp_build_identity "$SOURCE_REVISION" "$BIN/recall" "$CONTENTS/Info.plist" ;;
    1) stamp_verification_identity "$SOURCE_REVISION" "$CONTENTS/Info.plist" ;;
    *) echo "error: RECALL_VERIFICATION_ONLY must be 0 or 1" >&2; exit 1 ;;
esac

if [[ "${RECALL_VERIFICATION_ONLY-0}" == 1 ]]; then
    echo "==> Skipping Drive configuration in the verification build"
else
    if [[ -z "${RECALL_GOOGLE_CLIENT_ID:-}" && -f google-oauth.env ]]; then
        eval "$(tr -d '\r' <google-oauth.env)"
    fi
    if [[ -n "${RECALL_GOOGLE_CLIENT_ID:-}" && -n "${RECALL_GOOGLE_CLIENT_SECRET:-}" ]]; then
        echo "==> Adding the Google Drive sign-in client"
        /usr/libexec/PlistBuddy \
            -c "Add :RecallGoogleClientID string $RECALL_GOOGLE_CLIENT_ID" \
            -c "Add :RecallGoogleClientSecret string $RECALL_GOOGLE_CLIENT_SECRET" \
            "$CONTENTS/Info.plist"
    else
        echo "==> No Google client set: this build cannot sign in to Google Drive"
    fi
fi

echo "==> Choosing a signing identity"
IDENTITY="${RECALL_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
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

sign() {
    if [[ "$IDENTITY" == "-" ]]; then
        codesign --force --timestamp=none --sign - "$@"
    else
        codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$@"
    fi
}

xattr -cr "$APP"
sign "$CONTENTS/Frameworks/SQLCipher.framework"
sign "$CONTENTS/Frameworks/llama.framework"
sign --identifier "$BUNDLE_ID.digest-worker" "$CONTENTS/MacOS/recall-digest-worker"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$CONTENTS/MacOS/recall"
sign --identifier "$BUNDLE_ID" --entitlements "$ENTITLEMENTS" "$APP"

echo "==> Verifying"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q "device.audio-input" ||
    { echo "error: the app is missing the microphone entitlement"; exit 1; }
echo ""
echo "Built $APP"
if [[ "${RECALL_VERIFICATION_ONLY-0}" == 1 ]]; then
    echo "Verification only. Preflight the signed bundle before isolated launch."
    exit 0
fi
echo "Start it with: open $APP"
echo "CLI:           $CONTENTS/MacOS/recall status"
