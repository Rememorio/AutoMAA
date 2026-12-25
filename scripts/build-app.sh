#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
cd "$PROJECT_DIR"

APP_DIR="$PROJECT_DIR/.build/AutoMAA.app"
SIGNING_IDENTITY="-"
if (( $# )); then
    if [[ $# != 2 || $1 != --local-sign || ! $2 =~ '^[0-9A-Fa-f]{40}$' ]]; then
        print -u2 "Usage: ./scripts/build-app.sh [--local-sign <40-digit SHA-1 fingerprint>]"
        exit 2
    fi
    SIGNING_IDENTITY="${2:u}"
    if ! /usr/bin/security find-identity -v -p codesigning 2>/dev/null |
        /usr/bin/grep -E "^[[:space:]]*[0-9]+[)][[:space:]]+${SIGNING_IDENTITY}[[:space:]]+\"Apple Development: " >/dev/null; then
        print -u2 "No valid Apple Development signing identity matches the supplied fingerprint."
        exit 2
    fi
    APP_DIR="$PROJECT_DIR/.build/local/AutoMAA.app"
fi

SDK_PATH="$(/usr/bin/xcrun --sdk macosx --show-sdk-path)"
SDK_VERSION="$(/usr/bin/xcrun --sdk macosx --show-sdk-version)"
# Use the selected SDK for native window chrome and verify the linked metadata before packaging.
BUILD_ARGUMENTS=(-c release --build-system native --sdk "$SDK_PATH" --scratch-path "$PROJECT_DIR/.build/app-build")
swift build "${BUILD_ARGUMENTS[@]}" --product AutoMAA
swift build "${BUILD_ARGUMENTS[@]}" --product AutoMAARunner
swift build "${BUILD_ARGUMENTS[@]}" --product AutoMAAResourceProbe
swift build "${BUILD_ARGUMENTS[@]}" --product AutoMAAUpdater
BIN_DIR="$(swift build "${BUILD_ARGUMENTS[@]}" --show-bin-path)"
for EXECUTABLE in AutoMAA AutoMAARunner AutoMAAResourceProbe AutoMAAUpdater; do
    BUILT_SDK="$(/usr/bin/xcrun vtool -show-build "$BIN_DIR/$EXECUTABLE" | /usr/bin/awk '$1 == "sdk" { print $2; exit }')"
    if [[ "${BUILT_SDK%.0}" != "${SDK_VERSION%.0}" ]]; then
        print -u2 "$EXECUTABLE was linked with SDK $BUILT_SDK; expected the selected SDK $SDK_VERSION"
        exit 2
    fi
done
BUILD_VERSION="$(/bin/date -u +%Y%m%d%H%M%S)"
BUNDLE_IDENTIFIER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PROJECT_DIR/scripts/Info.plist")"

/bin/rm -rf -- "$APP_DIR"
/bin/mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
# Remove the linker's debug map with absolute source and object paths before signing.
for EXECUTABLE in AutoMAA AutoMAARunner AutoMAAResourceProbe AutoMAAUpdater; do
    /usr/bin/strip -S -o "$APP_DIR/Contents/MacOS/$EXECUTABLE" "$BIN_DIR/$EXECUTABLE"
done
/bin/cp "$PROJECT_DIR/scripts/Info.plist" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_VERSION" "$APP_DIR/Contents/Info.plist"
if [[ "$SIGNING_IDENTITY" != - ]]; then
    /usr/libexec/PlistBuddy -c 'Add :AutoMAALocalSigning bool true' "$APP_DIR/Contents/Info.plist"
fi
/bin/cp "$PROJECT_DIR/Assets/AutoMAA.icns" "$APP_DIR/Contents/Resources/AutoMAA.icns"
/bin/cp "$PROJECT_DIR/Assets/AutoMAA-logo.png" "$APP_DIR/Contents/Resources/AutoMAA-logo.png"
/bin/cp "$PROJECT_DIR/Assets/AutoMAA-overview.png" "$APP_DIR/Contents/Resources/AutoMAA-overview.png"
/bin/cp "$PROJECT_DIR/Assets/AutoMAA-slogan.png" "$APP_DIR/Contents/Resources/AutoMAA-slogan.png"
WEB_ROOT="$APP_DIR/Contents/Resources/RemoteWeb"
/bin/mkdir -p "$WEB_ROOT"
/bin/cp "$PROJECT_DIR"/RemoteWeb/{index.html,app.css,app.js,sw.js,manifest.webmanifest} "$WEB_ROOT/"
/usr/bin/sips -z 512 512 "$PROJECT_DIR/Assets/AutoMAA-logo.png" --out "$WEB_ROOT/icon.png" >/dev/null
/usr/bin/sips -z 192 192 "$PROJECT_DIR/Assets/AutoMAA-logo.png" --out "$WEB_ROOT/icon-192.png" >/dev/null
/usr/bin/sips -Z 512 "$PROJECT_DIR/Assets/AutoMAA-overview.png" --out "$WEB_ROOT/overview.png" >/dev/null
/bin/cp "$PROJECT_DIR/CHANGELOG.md" "$APP_DIR/Contents/Resources/CHANGELOG.md"

sign_bundle_component() {
    if [[ "$SIGNING_IDENTITY" == - ]]; then
        /usr/bin/codesign --force --sign - "$@"
    elif ! /usr/bin/codesign --force --sign "$SIGNING_IDENTITY" "$@" 2>/dev/null; then
        print -u2 "Local signing failed for ${@[-1]:t}. Check the certificate and keychain access."
        exit 2
    fi
}
sign_bundle_component --identifier "$BUNDLE_IDENTIFIER" "$APP_DIR/Contents/MacOS/AutoMAARunner"
sign_bundle_component --identifier "$BUNDLE_IDENTIFIER.resource-probe" "$APP_DIR/Contents/MacOS/AutoMAAResourceProbe"
sign_bundle_component --identifier "$BUNDLE_IDENTIFIER.updater" "$APP_DIR/Contents/MacOS/AutoMAAUpdater"
sign_bundle_component "$APP_DIR"
/usr/bin/codesign --verify --deep --strict "$APP_DIR"
RUNNER_IDENTIFIER="$(/usr/bin/codesign -dvv "$APP_DIR/Contents/MacOS/AutoMAARunner" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')"
if [[ "$RUNNER_IDENTIFIER" != "$BUNDLE_IDENTIFIER" ]]; then
    print -u2 "AutoMAARunner signing identifier mismatch: $RUNNER_IDENTIFIER"
    exit 2
fi
PROBE_IDENTIFIER="$(/usr/bin/codesign -dvv "$APP_DIR/Contents/MacOS/AutoMAAResourceProbe" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')"
if [[ "$PROBE_IDENTIFIER" != "$BUNDLE_IDENTIFIER.resource-probe" ]]; then
    print -u2 "AutoMAAResourceProbe signing identifier mismatch: $PROBE_IDENTIFIER"
    exit 2
fi
/usr/bin/touch "$APP_DIR"

echo "$APP_DIR"
