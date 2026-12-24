#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h:h}"
APP_PATH="$PROJECT_DIR/.build/AutoMAA.app"
TEST_ROOT="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/automaa-updater-test.XXXXXX")"
CURRENT_APP="$TEST_ROOT/Installed/AutoMAA.app"
STAGED_APP="$TEST_ROOT/Staged/AutoMAA.app"
RESULT_PATH="$TEST_ROOT/update-result.json"
LOCK_PATH="$TEST_ROOT/runner.lock"

cleanup() {
    /bin/rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT INT TERM

"$PROJECT_DIR/scripts/build-app.sh" >/dev/null
/bin/mkdir -p "${CURRENT_APP:h}" "${STAGED_APP:h}"
/usr/bin/ditto "$APP_PATH" "$CURRENT_APP"
/usr/bin/ditto "$APP_PATH" "$STAGED_APP"
/usr/bin/touch "$STAGED_APP/Contents/Resources/updater-test-marker"
/usr/bin/codesign --force --deep --sign - "$STAGED_APP"
CORE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$STAGED_APP/Contents/Info.plist")"
RELEASE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' "$STAGED_APP/Contents/Info.plist" 2>/dev/null || print -r -- "$CORE_VERSION")"
if [[ "${RELEASE_VERSION%%[-+]*}" != "$CORE_VERSION" ]]; then
    print -u2 "Release version $RELEASE_VERSION does not match bundle core version $CORE_VERSION"
    exit 2
fi

run_test_updater() {
    local installed="$1" candidate="$2"
    /bin/rm -f "$RESULT_PATH"
    "$installed/Contents/MacOS/AutoMAAUpdater" \
        --pid 0 \
        --current-app "$installed" \
        --new-app "$candidate" \
        --expected-version "$RELEASE_VERSION" \
        --result "$RESULT_PATH" \
        --lock "$LOCK_PATH" \
        --no-relaunch
}

run_test_updater "$CURRENT_APP" "$STAGED_APP"
/bin/test -f "$CURRENT_APP/Contents/Resources/updater-test-marker"
/bin/test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CURRENT_APP/Contents/Info.plist")" = "$CORE_VERSION"
INSTALLED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :AutoMAAReleaseVersion' "$CURRENT_APP/Contents/Info.plist" 2>/dev/null || /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CURRENT_APP/Contents/Info.plist")"
/bin/test "$INSTALLED_VERSION" = "$RELEASE_VERSION"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$CURRENT_APP"
/usr/bin/plutil -extract status raw "$RESULT_PATH" | /usr/bin/grep -qx success

expect_forged_signing_rejection() {
    local installed="$1" candidate="$2"
    /bin/cp "$installed/Contents/Info.plist" "$TEST_ROOT/before.plist"
    if run_test_updater "$installed" "$candidate" 2>"$TEST_ROOT/rejection.log"; then
        print -u2 "Updater accepted a forged local signing flag"
        exit 2
    fi
    /usr/bin/plutil -extract status raw "$RESULT_PATH" | /usr/bin/grep -qx failure
    /usr/bin/plutil -extract message raw "$RESULT_PATH" | /usr/bin/grep -q 'Apple Development'
    /usr/bin/cmp "$TEST_ROOT/before.plist" "$installed/Contents/Info.plist"
    /usr/bin/codesign --verify --deep --strict "$installed"
}

# Neither the installed app nor its replacement can claim local signing with an ad hoc signature.
/usr/bin/plutil -insert AutoMAALocalSigning -bool YES "$CURRENT_APP/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$CURRENT_APP"
/usr/bin/codesign --verify --deep --strict "$CURRENT_APP"
expect_forged_signing_rejection "$CURRENT_APP" "$STAGED_APP"
expect_forged_signing_rejection "$STAGED_APP" "$CURRENT_APP"

print "AutoMAA updater smoke test passed"
