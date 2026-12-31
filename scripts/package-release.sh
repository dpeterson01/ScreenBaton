#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

dry_run=false
if [[ $# == 1 && "$1" == --dry-run ]]; then
    dry_run=true
elif [[ $# != 0 ]]; then
    echo 'Usage: bash scripts/package-release.sh [--dry-run]' >&2
    exit 2
fi

profile="${NOTARY_PROFILE:-ScreenBaton}"
identity=-
timestamp=--timestamp=none
if ! "$dry_run"; then
    # Select only a locally usable Developer ID Application certificate.
    identities="$(security find-identity -v -p codesigning |
        awk -F '"' '$2 ~ /^Developer ID Application: / { print $2 }')"
    identity="${DEVELOPER_ID_APPLICATION:-$identities}"
    if [[ "$identity" != "Developer ID Application: "* || "$identity" == *$'\n'* ]] ||
        ! grep -Fxq -- "$identity" <<< "$identities"; then
        echo 'A valid Developer ID Application identity is required. If several exist, set DEVELOPER_ID_APPLICATION to the full certificate name.' >&2
        exit 1
    fi
    timestamp=--timestamp
    xcrun notarytool history --keychain-profile "$profile" >/dev/null
fi

mkdir -p .build
stage="$(mktemp -d "$PWD/.build/package.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
SCREENBATON_STAGE="$stage" bash scripts/build-app.sh --package-only
app="$stage/ScreenBaton.app"
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
framework="$app/Contents/Frameworks/Sparkle.framework"
helpers="$framework/Versions/B"
sign() {
    codesign --force --sign "$identity" --options runtime "$timestamp" "$@"
}
sign "$helpers/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$helpers/XPCServices/Downloader.xpc"
sign "$helpers/Autoupdate"
sign "$helpers/Updater.app"
sign "$framework"
sign "$app"
codesign --verify --deep --strict "$app"

if ! "$dry_run"; then
    ditto -c -k --keepParent "$app" "$stage/submission.zip"
    xcrun notarytool submit "$stage/submission.zip" --keychain-profile "$profile" \
        --wait --output-format json | tee "$stage/result.json"
    if [[ "$(plutil -extract status raw "$stage/result.json")" != Accepted ]]; then
        echo 'Notarization failed. Use xcrun notarytool log with the submission ID and Keychain profile.' >&2
        exit 1
    fi
    xcrun stapler staple "$app"
fi

# Sparkle must sign the exact ZIP containing the stapled app.
mkdir "$stage/dist"
archive="$stage/dist/ScreenBaton-$version.zip"
ditto -c -k --keepParent "$app" "$archive"
ditto -x -k "$archive" "$stage/check"
unpacked="$stage/check/ScreenBaton.app"
codesign --verify --deep --strict "$unpacked"
if "$dry_run"; then
    echo "Dry run passed for v$version. Ad hoc only, no submission or release files."
    exit 0
fi
xcrun stapler validate "$unpacked"
syspolicy_check distribution "$unpacked"
.build/sparkle/bin/generate_appcast --account io.github.dpeterson01.ScreenBaton \
    --download-url-prefix "https://github.com/dpeterson01/ScreenBaton/releases/download/v$version/" "$stage/dist"
grep -q 'sparkle:edSignature=' "$stage/dist/appcast.xml"
output="$(mktemp -d "$PWD/.build/release-$version.XXXXXX")"
mv "$archive" "$stage/dist/appcast.xml" "$output/"
printf 'Ready for release v%s in %s\n' "$version" "$output"
