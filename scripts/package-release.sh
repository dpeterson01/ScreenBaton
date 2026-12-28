#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bash scripts/build-app.sh --package-only
app=.build/ScreenBaton.app
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
output="$(mktemp -d "$PWD/.build/release-$version.XXXXXX")"
ditto -c -k --keepParent "$app" "$output/ScreenBaton-$version.zip"
.build/sparkle/bin/generate_appcast --account io.github.dpeterson01.ScreenBaton \
    --download-url-prefix "https://github.com/dpeterson01/ScreenBaton/releases/download/v$version/" "$output"
grep -q 'sparkle:edSignature=' "$output/appcast.xml"
printf 'Ready for release v%s in %s\n' "$version" "$output"
