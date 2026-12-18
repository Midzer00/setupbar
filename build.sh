#!/bin/zsh
# Builds SetupBar.app into ./build. Pass --install to copy it to /Applications and relaunch.
# Version: VERSION (shown to users) and BUILD_NUMBER (an integer Sparkle compares; raise it for every
# release). The website DMG and the update feed come from tools/make_dmg.sh.
#
# Signing, picked in this order:
#   1. SETUPBAR_SIGN_IDENTITY=<name or SHA-1>  your own code-signing identity from your keychain (for
#      example an "Apple Development" certificate). Permissions survive rebuilds and the root helper
#      accepts only an app signed with that same certificate. A self-signed certificate works too;
#      SETUPBAR_SIGN_KEYCHAIN names its keychain if that isn't in your search list.
#   2. The maintainer's certificate in .signing/ (official builds). SETUPBAR_SIGNING_DIR points
#      somewhere else, e.g. a missing folder to try the path below.
#   3. Ad-hoc. Works for everything except the root helper (battery discharge, lid-closed awake),
#      which then refuses every client, because an ad-hoc signature can't tell this app apart from any
#      other program. To run it anyway, name the clients it should accept at build time:
#        SETUPBAR_HELPER_REQUIREMENT='identifier "com.midzero.kvmhub"' ./build.sh
#      That lets any local program that signs itself with this identifier drive the helper; prefer 1.
set -euo pipefail
cd "$(dirname "$0")"

SIGNING_DIR="${SETUPBAR_SIGNING_DIR:-$PWD/.signing}"
KEYCHAIN="$SIGNING_DIR/kvmhub.keychain-db"
KEYCHAIN_ARGS=()
LINK_ARGS=()
if [[ -n "${SETUPBAR_SIGN_IDENTITY:-}" ]]; then
    MODE=own
    IDENTITY=$SETUPBAR_SIGN_IDENTITY
    # Optional: a keychain outside the search list, e.g. one holding a self-signed certificate.
    [[ -n "${SETUPBAR_SIGN_KEYCHAIN:-}" ]] && KEYCHAIN_ARGS=(--keychain "$SETUPBAR_SIGN_KEYCHAIN")
    security find-identity -p codesigning ${SETUPBAR_SIGN_KEYCHAIN:+"$SETUPBAR_SIGN_KEYCHAIN"} | grep -qF -- "$IDENTITY" || {
        echo "error: no code-signing identity matching \"$IDENTITY\" ${SETUPBAR_SIGN_KEYCHAIN:+in $SETUPBAR_SIGN_KEYCHAIN}" >&2
        echo "       (list them with: security find-identity -p codesigning)" >&2
        exit 1
    }
elif [[ -f "$KEYCHAIN" ]]; then
    MODE=official
    # Password: SETUPBAR_KEYCHAIN_PASSWORD, else the file next to the keychain, else macOS asks.
    KC_PASS="${SETUPBAR_KEYCHAIN_PASSWORD:-}"
    [[ -z "$KC_PASS" && -f "$SIGNING_DIR/keychain-password" ]] && KC_PASS=$(<"$SIGNING_DIR/keychain-password")
    if [[ -n "$KC_PASS" ]]; then
        security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
    else
        security unlock-keychain "$KEYCHAIN"
    fi
    unset KC_PASS
    IDENTITY=$(security find-identity -p codesigning "$KEYCHAIN" | awk '/KVMHub Local Signing/ {print $2; exit}')
    [[ -n "$IDENTITY" ]] || { echo "error: no \"KVMHub Local Signing\" identity in $KEYCHAIN" >&2; exit 1; }
    KEYCHAIN_ARGS=(--keychain "$KEYCHAIN")
else
    MODE=adhoc
    IDENTITY=-
    echo "note: no signing certificate ($KEYCHAIN not found, SETUPBAR_SIGN_IDENTITY not set): signing ad-hoc."
    echo "      macOS asks for Accessibility and Audio Capture again after every rebuild."
    if [[ -n "${SETUPBAR_HELPER_REQUIREMENT:-}" ]]; then
        # The helper reads the requirement from this section of its own binary (see makeClientRequirement).
        # The file name carries a hash of the text: SwiftPM relinks when the flags change, not the file.
        mkdir -p .build
        REQ_FILE="$PWD/.build/helper-client-requirement-$(print -rn -- "$SETUPBAR_HELPER_REQUIREMENT" | shasum | cut -c1-12)"
        print -rn -- "$SETUPBAR_HELPER_REQUIREMENT" > "$REQ_FILE"
        LINK_ARGS=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __sb_clientreq -Xlinker "$REQ_FILE")
        echo "      Root helper accepts clients matching: $SETUPBAR_HELPER_REQUIREMENT"
    else
        echo "      The root helper will refuse every client (battery discharge, lid-closed awake). Sign with"
        echo "      SETUPBAR_SIGN_IDENTITY, or see SETUPBAR_HELPER_REQUIREMENT at the top of this script."
    fi
fi
if [[ $MODE != adhoc && -n "${SETUPBAR_HELPER_REQUIREMENT:-}" ]]; then
    echo "note: SETUPBAR_HELPER_REQUIREMENT is ignored: a certificate-signed helper only accepts its own certificate."
fi

swift build -c release --arch arm64 "${LINK_ARGS[@]}"
BIN="$(swift build -c release --arch arm64 "${LINK_ARGS[@]}" --show-bin-path)/KVMHub"
APP=build/SetupBar.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SetupBar"
# Icons come from tools/make_icons.swift (run it again after changing the artwork).
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png "$APP/Contents/Resources/"
# Translations: Turkish is the source language, en.lproj holds the English strings.
cp -R Resources/*.lproj "$APP/Contents/Resources/"
HELPER="$APP/Contents/Library/LaunchServices/com.midzero.kvmhub.helper"
mkdir -p "$(dirname "$HELPER")"
cp "$(dirname "$BIN")/KVMHubHelper" "$HELPER"
# Sparkle (automatic updates). The app isn't sandboxed, so Sparkle's XPC services aren't needed.
mkdir -p "$APP/Contents/Frameworks"
ditto "$(dirname "$BIN")/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" "$APP/Contents/Frameworks/Sparkle.framework/XPCServices"
VERSION=$(tr -d '[:space:]' < VERSION)
BUILD=$(tr -d '[:space:]' < BUILD_NUMBER)
# The update feed serves the official build: a self-built copy only checks when asked to (Settings → General).
AUTO_CHECK=$([[ $MODE == official ]] && echo true || echo false)
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.midzero.kvmhub</string>
    <key>CFBundleDevelopmentRegion</key><string>tr</string>
    <key>CFBundleLocalizations</key><array><string>tr</string><string>en</string></array>
    <key>CFBundleName</key><string>SetupBar</string>
    <key>CFBundleDisplayName</key><string>SetupBar</string>
    <key>CFBundleExecutable</key><string>SetupBar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>NSHumanReadableCopyright</key><string>SetupBar by MidZero · © 2026 Ömer Dursun</string>
    <key>CFBundleVersion</key><string>$BUILD</string>
    <key>SUFeedURL</key><string>https://setupbar.com/appcast.xml</string>
    <key>SUPublicEDKey</key><string>8C0qLuyNLs8J8PVYfvaU7pbGS6SgggzNVzW0wfa3MmI=</string>
    <key>SUEnableAutomaticChecks</key><$AUTO_CHECK/>
    <key>SUScheduledCheckInterval</key><integer>86400</integer>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>LSUIElement</key><true/>
    <key>CFBundleURLTypes</key><array><dict>
        <key>CFBundleURLName</key><string>com.midzero.setupbar</string>
        <key>CFBundleURLSchemes</key><array><string>setupbar</string></array>
    </dict></array>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAudioCaptureUsageDescription</key><string>Monitör (HDMI/DisplayPort) çıkışında macOS ses seviyesini ayarlayabilmek için sistem sesi SetupBar üzerinden geçirilir.</string>
</dict>
</plist>
PLIST
# A stable identity keeps the designated requirement constant, so the Accessibility and Audio
# Capture permissions survive updates (ad-hoc signatures change with every build), and the root
# helper accepts only an app signed with the same certificate. Distributed builds use it too: other
# Macs don't trust it (first launch needs "Open Anyway", as with any app without a Developer ID),
# but the signature still can't be forged without the private key in .signing/.
# A self-built copy does the same with its own identity (SETUPBAR_SIGN_IDENTITY) or falls back to ad-hoc.
SP="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --force --sign "$IDENTITY" "${KEYCHAIN_ARGS[@]}" --identifier com.midzero.kvmhub.helper "$HELPER"
codesign --force --sign "$IDENTITY" "${KEYCHAIN_ARGS[@]}" "$SP/Autoupdate" "$SP/Updater.app"
codesign --force --sign "$IDENTITY" "${KEYCHAIN_ARGS[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$IDENTITY" "${KEYCHAIN_ARGS[@]}" --identifier com.midzero.kvmhub "$APP"
echo "Built $APP ($MODE signature)"

if [[ "${1:-}" == "--install" ]]; then
    # KVMHub was the app's earlier name: replace that copy too.
    pkill -x SetupBar 2>/dev/null || true
    pkill -x KVMHub 2>/dev/null || true
    # LaunchServices refuses to open an app that is still shutting down (-600).
    while pgrep -x SetupBar >/dev/null || pgrep -x KVMHub >/dev/null; do sleep 0.2; done
    rm -rf /Applications/SetupBar.app /Applications/KVMHub.app
    cp -R "$APP" /Applications/
    open /Applications/SetupBar.app
    echo "Installed to /Applications/SetupBar.app"
fi
