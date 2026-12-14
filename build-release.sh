#!/usr/bin/env bash
#
# Build and sign the release packages of the app, check them, and copy them to dist/.
#
#   Android: app bundle for Google Play (.aab) and APK, signed with the upload key.
#   iOS:     IPA for App Store Connect (TestFlight), signed for App Store distribution.
#
# Host: macOS with Xcode, Flutter and the Android SDK. Android only also works on Linux.
# The engine libraries come from git (see README.md, Build). This script does not build them.
#
# Usage:
#   ./build-release.sh              # Android and iOS
#   ./build-release.sh android      # Android only
#   ./build-release.sh ios          # iOS only
#
# Environment:
#   KEYS_DIR           folder with key.properties (default: _keys in the repository). Used only when
#                      app/android/key.properties is not there: the script copies it there.
#   OUT_DIR            output folder (default: dist in the repository)
#   UPLOAD_KEY_SHA256  SHA-256 of the upload key certificate (default: the key on record). The
#                      Android packages must have this signature.
#   CLEAN=1            run "flutter clean" first
#   ALLOW_DIRTY=1      build when the work tree has changes that are not committed
#
# Output: $OUT_DIR/<version>/ with koreader-mobile-<version>.aab, .apk, .ipa and SHA256SUMS.
# A run for one platform keeps the package of the other platform from an earlier run there.
# The Xcode archive (with the debug symbols) stays in app/build/ios/archive/Runner.xcarchive.
#
# Nothing is uploaded. Upload the IPA with Transporter or the Xcode Organizer, and the bundle in
# the Google Play Console.
#
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$REPO_DIR/app"
KEYS_DIR="${KEYS_DIR:-$REPO_DIR/_keys}"
OUT_DIR="${OUT_DIR:-$REPO_DIR/dist}"
UPLOAD_KEY_SHA256="${UPLOAD_KEY_SHA256:-4BC5057CCE6332949F77BC928F7F0DB6D2449DCFEB17EB937B39839CCCA8D59E}"
KEY_PROPERTIES="$APP_DIR/android/key.properties"

log()  { printf '\n==> %s\n' "$*"; }
ok()   { printf '    OK: %s\n' "$*"; }
fail() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

# Upper case, no colons, no spaces: one form for fingerprints from apksigner and keytool.
norm_sha() { tr -d ': \n' | tr '[:lower:]' '[:upper:]'; }

# ---- Arguments ---------------------------------------------------------------------------------

DO_ANDROID=0
DO_IOS=0
if [ $# -eq 0 ]; then
    DO_ANDROID=1
    DO_IOS=1
fi
for arg in "$@"; do
    case "$arg" in
        android) DO_ANDROID=1 ;;
        ios)     DO_IOS=1 ;;
        -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
        *) fail "unknown argument '$arg' (use android, ios or both)" ;;
    esac
done

# ---- Checks before the build -------------------------------------------------------------------

log "Checks"

command -v flutter >/dev/null || fail "flutter is not in PATH"
if [ "$DO_IOS" = 1 ] && [ "$(uname -s)" != Darwin ]; then
    fail "the iOS build needs macOS"
fi

VERSION="$(sed -n 's/^version: *\([^ ]*\).*/\1/p' "$APP_DIR/pubspec.yaml")"
VERSION_NAME="${VERSION%%+*}"
BUILD_NUMBER="${VERSION#*+}"
if [ -z "$VERSION_NAME" ] || [ -z "$BUILD_NUMBER" ] || [ "$VERSION_NAME" = "$VERSION" ]; then
    fail "cannot read 'version: <name>+<build>' from app/pubspec.yaml"
fi
ok "version $VERSION_NAME ($BUILD_NUMBER) from app/pubspec.yaml"

COMMIT="$(git -C "$REPO_DIR" rev-parse --short HEAD)"
if [ -n "$(git -C "$REPO_DIR" status --porcelain)" ]; then
    if [ "${ALLOW_DIRTY:-0}" = 1 ]; then
        echo "    WARNING: the work tree has changes that are not committed (ALLOW_DIRTY=1)"
    else
        git -C "$REPO_DIR" status --short
        fail "the work tree has changes that are not committed. Commit them, or set ALLOW_DIRTY=1"
    fi
fi
ok "commit $COMMIT"

if [ "$DO_ANDROID" = 1 ]; then
    [ -f "$APP_DIR/android/app/src/main/jniLibs/arm64-v8a/libcre_ffi.so" ] \
        || fail "engine library for Android is missing (app/android/app/src/main/jniLibs/arm64-v8a)"

    # Without key.properties, Gradle signs release builds with the debug key.
    if [ -f "$KEY_PROPERTIES" ]; then
        if [ -f "$KEYS_DIR/key.properties" ] && ! cmp -s "$KEY_PROPERTIES" "$KEYS_DIR/key.properties"; then
            fail "app/android/key.properties is not the same as $KEYS_DIR/key.properties. Remove the one that is wrong"
        fi
    elif [ -f "$KEYS_DIR/key.properties" ]; then
        cp "$KEYS_DIR/key.properties" "$KEY_PROPERTIES"
        chmod 600 "$KEY_PROPERTIES"
        ok "copied key.properties from $KEYS_DIR (git ignores it)"
    else
        fail "no app/android/key.properties and no $KEYS_DIR/key.properties (see README.md, Release signing)"
    fi
    store_file="$(sed -n 's/^storeFile=//p' "$KEY_PROPERTIES" | tr -d '\r')"
    case "$store_file" in
        /*) store_path="$store_file" ;;
        *)  store_path="$APP_DIR/android/app/$store_file" ;;
    esac
    [ -f "$store_path" ] || fail "keystore not found: $store_path (storeFile in app/android/key.properties)"
    ok "upload keystore $store_path"

    # apksigner and aapt2 from the newest build tools of the Android SDK.
    sdk_dir="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
    if [ -z "$sdk_dir" ] && [ -f "$APP_DIR/android/local.properties" ]; then
        sdk_dir="$(sed -n 's/^sdk.dir=//p' "$APP_DIR/android/local.properties")"
    fi
    [ -d "$sdk_dir/build-tools" ] || fail "Android SDK not found (set ANDROID_HOME)"
    build_tools="$sdk_dir/build-tools/$(ls "$sdk_dir/build-tools" | sort -V | tail -1)"
    APKSIGNER="$build_tools/apksigner"
    AAPT2="$build_tools/aapt2"
    [ -x "$APKSIGNER" ] && [ -x "$AAPT2" ] || fail "apksigner or aapt2 not found in $build_tools"
    command -v keytool >/dev/null || fail "keytool (JDK) is not in PATH"
fi

if [ "$DO_IOS" = 1 ]; then
    [ -f "$APP_DIR/ios/CreEngine/iphoneos/libcre_ffi.a" ] \
        || fail "engine library for iOS is missing (app/ios/CreEngine/iphoneos/libcre_ffi.a)"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

DEST="$OUT_DIR/$VERSION"
mkdir -p "$DEST"

cd "$APP_DIR"
if [ "${CLEAN:-0}" = 1 ]; then
    log "flutter clean"
    flutter clean
fi
log "flutter pub get"
flutter pub get

# ---- Android -----------------------------------------------------------------------------------

if [ "$DO_ANDROID" = 1 ]; then
    AAB="$APP_DIR/build/app/outputs/bundle/release/app-release.aab"
    APK="$APP_DIR/build/app/outputs/flutter-apk/app-release.apk"
    # Remove old outputs, so that the checks below see only the new ones.
    rm -f "$AAB" "$APK"

    log "Android: app bundle"
    flutter build appbundle --release
    log "Android: APK"
    flutter build apk --release
    [ -f "$AAB" ] && [ -f "$APK" ] || fail "Flutter did not write the bundle or the APK"

    log "Android: checks"
    expected="$(printf '%s' "$UPLOAD_KEY_SHA256" | norm_sha)"

    "$APKSIGNER" verify "$APK" || fail "APK signature is not valid"
    # Whole outputs are read into variables first: with pipefail, a reader that stops early
    # (head, grep -q) can end the writer with SIGPIPE and fail the pipe.
    certs="$("$APKSIGNER" verify --print-certs "$APK")"
    apk_sha="$(printf '%s\n' "$certs" | sed -n 's/^Signer #1 certificate SHA-256 digest: //p' | norm_sha)"
    [ "$apk_sha" = "$expected" ] || fail "APK is not signed with the upload key (certificate SHA-256 $apk_sha)"
    ok "APK signed with the upload key"

    certs="$(keytool -printcert -jarfile "$AAB")"
    aab_sha="$(printf '%s\n' "$certs" | sed -n 's/^[[:space:]]*SHA256: //p' | sed -n 1p | norm_sha)"
    [ "$aab_sha" = "$expected" ] || fail "bundle is not signed with the upload key (certificate SHA-256 $aab_sha)"
    ok "bundle signed with the upload key"

    badging="$("$AAPT2" dump badging "$APK")"
    badging="$(printf '%s\n' "$badging" | sed -n 1p)"
    case "$badging" in
        *"name='com.smart4smart.koreader' versionCode='$BUILD_NUMBER' versionName='$VERSION_NAME'"*) ;;
        *) fail "APK id or version is not as expected: $badging" ;;
    esac
    ok "APK com.smart4smart.koreader $VERSION_NAME ($BUILD_NUMBER)"

    # Release builds contain only arm64-v8a: git has the engine only for that ABI.
    for pkg in "$APK" "$AAB"; do
        entries="$(unzip -Z1 "$pkg")"
        abis="$(printf '%s\n' "$entries" | sed -n 's#^\(base/\)\{0,1\}lib/\([^/]*\)/.*#\2#p' | sort -u | tr '\n' ' ')"
        [ "$abis" = "arm64-v8a " ] || fail "$(basename "$pkg") has the ABIs '$abis', expected only arm64-v8a"
        case "$entries" in
            *lib/arm64-v8a/libcre_ffi.so*) ;;
            *) fail "$(basename "$pkg") has no engine library" ;;
        esac
    done
    ok "only arm64-v8a, engine library included"

    cp "$AAB" "$DEST/koreader-mobile-$VERSION.aab"
    cp "$APK" "$DEST/koreader-mobile-$VERSION.apk"
fi

# ---- iOS ---------------------------------------------------------------------------------------

if [ "$DO_IOS" = 1 ]; then
    IPA_DIR="$APP_DIR/build/ios/ipa"
    rm -rf "$IPA_DIR"

    # Automatic signing with the team of the Xcode project. Xcode must be signed in to that team.
    log "iOS: IPA for App Store Connect"
    flutter build ipa --release

    shopt -s nullglob
    ipas=("$IPA_DIR"/*.ipa)
    shopt -u nullglob
    [ ${#ipas[@]} -eq 1 ] || fail "expected one IPA in $IPA_DIR, found ${#ipas[@]}"
    IPA="${ipas[0]}"

    log "iOS: checks"
    unzip -q "$IPA" -d "$TMP_DIR/ipa"
    app="$TMP_DIR/ipa/Payload/Runner.app"
    [ -d "$app" ] || fail "no Payload/Runner.app in the IPA"

    codesign --verify --deep --strict "$app" || fail "app signature is not valid"
    sig_info="$(codesign -dvv "$app" 2>&1)"
    authority="$(printf '%s\n' "$sig_info" | sed -n 's/^Authority=//p' | sed -n 1p)"
    case "$authority" in
        "Apple Distribution:"*) ;;
        *) fail "app is not signed for distribution (signer: $authority)" ;;
    esac
    ok "signed by $authority"

    security cms -D -i "$app/embedded.mobileprovision" > "$TMP_DIR/profile.plist" 2>/dev/null \
        || fail "cannot read the provisioning profile"
    if /usr/libexec/PlistBuddy -c 'Print ProvisionedDevices' "$TMP_DIR/profile.plist" >/dev/null 2>&1; then
        fail "the provisioning profile lists devices: it is not an App Store profile"
    fi
    [ "$(/usr/libexec/PlistBuddy -c 'Print Entitlements:get-task-allow' "$TMP_DIR/profile.plist")" = false ] \
        || fail "the provisioning profile allows a debugger: it is not an App Store profile"
    ok "App Store profile: $(/usr/libexec/PlistBuddy -c 'Print Name' "$TMP_DIR/profile.plist")"

    ios_name="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Info.plist")"
    ios_build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Info.plist")"
    ios_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")"
    [ "$ios_id" = com.smart4smart.koreader ] || fail "bundle id is $ios_id"
    [ "$ios_name" = "$VERSION_NAME" ] && [ "$ios_build" = "$BUILD_NUMBER" ] \
        || fail "IPA version is $ios_name ($ios_build), expected $VERSION_NAME ($BUILD_NUMBER)"
    ok "IPA $ios_id $ios_name ($ios_build)"

    # Release builds strip the engine functions unless the linker keeps them
    # (app/ios/Flutter/CreEngine.xcconfig). Each CRE_API function must be exported.
    expected_cre="$(grep -c '^CRE_API ' "$REPO_DIR/native/src/cre_ffi.h")"
    symbols="$(nm -gU "$app/Runner")"
    exported_cre="$(printf '%s\n' "$symbols" | grep -c ' T _cre_' || true)"
    [ "$exported_cre" = "$expected_cre" ] \
        || fail "the app exports $exported_cre engine functions, native/src/cre_ffi.h has $expected_cre"
    ok "$exported_cre of $expected_cre engine functions exported"

    cp "$IPA" "$DEST/koreader-mobile-$VERSION.ipa"
fi

# ---- Result ------------------------------------------------------------------------------------

(cd "$DEST" && rm -f SHA256SUMS && shasum -a 256 koreader-mobile-"$VERSION".* > SHA256SUMS)

log "Done: version $VERSION_NAME ($BUILD_NUMBER), commit $COMMIT"
ls -l "$DEST"
[ "$DO_IOS" = 1 ] && echo "Xcode archive: $APP_DIR/build/ios/archive/Runner.xcarchive"
echo "Nothing was uploaded."
