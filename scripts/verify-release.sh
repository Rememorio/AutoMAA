#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
INFO_PLIST="$PROJECT_DIR/scripts/Info.plist"
CORE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' "$INFO_PLIST" 2>/dev/null || print -r -- "$CORE_VERSION")"
if [[ "${VERSION%%[-+]*}" != "$CORE_VERSION" ]]; then
    print -u2 "Release version $VERSION does not match bundle core version $CORE_VERSION"
    exit 2
fi
DMG_PATH="$PROJECT_DIR/dist/AutoMAA-$VERSION-macOS-arm64.dmg"
CHECKSUM_PATH="$DMG_PATH.sha256"
MOUNT_DIR="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/automaa-release-mount.XXXXXX")"
MOUNTED=false

cleanup() {
    if [[ "$MOUNTED" == true ]]; then
        /usr/bin/hdiutil detach "$MOUNT_DIR" >/dev/null || true
    fi
    /bin/rm -rf -- "$MOUNT_DIR"
}
trap cleanup EXIT INT TERM

cd "$PROJECT_DIR"

if [[ -n "$(git status --porcelain --untracked-files=all)" ]]; then
    print -u2 "Release verification requires a clean worktree"
    exit 2
fi

./scripts/check-public-content.sh
python3 -B scripts/test-update-feed.py
swift test --parallel
./scripts/build-app.sh >/dev/null
./scripts/test-updater.sh
npm ci
npm run docs:build
./scripts/package-dmg.sh "$VERSION"

/usr/bin/codesign --verify --deep --strict --verbose=2 "$PROJECT_DIR/.build/AutoMAA.app"
/usr/bin/hdiutil verify "$DMG_PATH"
(cd "$PROJECT_DIR/dist" && /usr/bin/shasum -a 256 -c "${CHECKSUM_PATH:t}")

/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$MOUNT_DIR" "$DMG_PATH" >/dev/null
MOUNTED=true

APP_PATH="$MOUNT_DIR/AutoMAA.app"
/bin/test -d "$APP_PATH"
/bin/test -L "$MOUNT_DIR/Applications"
/bin/test "$(/usr/bin/readlink "$MOUNT_DIR/Applications")" = "/Applications"
/bin/test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")" = "$CORE_VERSION"
PACKAGED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' "$APP_PATH/Contents/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
/bin/test "$PACKAGED_VERSION" = "$VERSION"
/bin/test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Contents/Info.plist")" = "com.rememorio.AutoMAA"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"
if /usr/bin/plutil -extract AutoMAALocalSigning raw "$APP_PATH/Contents/Info.plist" >/dev/null 2>&1; then
    print -u2 "Public DMG must not opt in to local signing"
    exit 1
fi
for EXECUTABLE in AutoMAA AutoMAARunner AutoMAAResourceProbe AutoMAAUpdater; do
    BINARY="$APP_PATH/Contents/MacOS/$EXECUTABLE"
    /usr/bin/codesign -dvv "$BINARY" 2>&1 | /usr/bin/grep -x 'Signature=adhoc' >/dev/null
    if LC_ALL=C /usr/bin/grep -aFq -e "$PROJECT_DIR/" -e "/Users/" "$BINARY"; then
        print -u2 "Local path found in $EXECUTABLE"
        exit 1
    fi
    /usr/bin/file "$BINARY" | /usr/bin/grep -q arm64
done
RUNNER_IDENTIFIER="$(/usr/bin/codesign -dvv "$APP_PATH/Contents/MacOS/AutoMAARunner" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')"
/bin/test "$RUNNER_IDENTIFIER" = "com.rememorio.AutoMAA"
PROBE_IDENTIFIER="$(/usr/bin/codesign -dvv "$APP_PATH/Contents/MacOS/AutoMAAResourceProbe" 2>&1 | /usr/bin/sed -n 's/^Identifier=//p')"
/bin/test "$PROBE_IDENTIFIER" = "com.rememorio.AutoMAA.resource-probe"
./scripts/smoke-test-app.sh "$APP_PATH"

/usr/bin/hdiutil detach "$MOUNT_DIR" >/dev/null
MOUNTED=false

print "AutoMAA v$VERSION release verification passed"
