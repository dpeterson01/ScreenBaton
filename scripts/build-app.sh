#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then
    printf 'Usage: bash scripts/build-app.sh [Applications-directory]\n' >&2
    exit 1
fi
directory="${1:-/Applications}"
destination="$directory/ScreenBaton.app"
if pgrep -x ScreenBaton >/dev/null; then
    printf 'Choose Quit ScreenBaton before building and installing the app.\n' >&2
    exit 1
else
    result=$?
    if [[ $result -ne 1 ]]; then
        printf 'Cannot check whether ScreenBaton is running (pgrep exit %s).\n' "$result" >&2
        exit 1
    fi
fi
if [[ ! -d "$directory" || ! -w "$directory" ]]; then
    printf 'Installation directory must exist and be writable: %s\n' "$directory" >&2
    printf 'You can create ~/Applications and pass it as the installation directory.\n' >&2
    exit 1
fi
if [[ -L "$destination" || ( -e "$destination" && ! -d "$destination" ) ]]; then
    printf 'Refusing to replace a symlink or non-directory: %s\n' "$destination" >&2
    exit 1
fi
if [[ -d "$destination" ]]; then
    identifier="$(plutil -extract CFBundleIdentifier raw "$destination/Contents/Info.plist")"
    if [[ "$identifier" != io.github.dpeterson01.ScreenBaton ]]; then
        printf 'Refusing to replace an unrelated app: %s\n' "$destination" >&2
        exit 1
    fi
fi

swift build -c release
bin="$(swift build -c release --show-bin-path)"
app="$PWD/.build/ScreenBaton.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin/ScreenBaton" "$app/Contents/MacOS/ScreenBaton"
swift scripts/generate-icon.swift "$PWD/.build/ScreenBaton.iconset"
iconutil --convert icns --output "$app/Contents/Resources/ScreenBaton.icns" "$PWD/.build/ScreenBaton.iconset"
/usr/libexec/PlistBuddy -c 'Clear dict' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string ScreenBaton' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string ScreenBaton.icns' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string io.github.dpeterson01.ScreenBaton' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleName string ScreenBaton' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundlePackageType string APPL' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 0.1.0' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 3' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSMinimumSystemVersion string 14.0' "$app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :LSUIElement bool true' "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf 'Built and ad-hoc signed: %s\n' "$app"

staging="$(mktemp -d "$directory/.ScreenBaton-install.XXXXXX")"
cleanup() {
    if [[ -d "$staging/previous.app" ]]; then
        if [[ ! -e "$destination" ]] && mv "$staging/previous.app" "$destination"; then
            printf 'Restored the previous app after an interrupted installation.\n' >&2
        else
            printf 'Previous app retained at %s/previous.app\n' "$staging" >&2
            return
        fi
    fi
    rm -r -- "$staging"
}
trap cleanup EXIT
ditto "$app" "$staging/ScreenBaton.app"
codesign --verify --strict "$staging/ScreenBaton.app"
if [[ -d "$destination" ]]; then
    mv "$destination" "$staging/previous.app"
fi
if ! mv "$staging/ScreenBaton.app" "$destination"; then
    printf 'Installation failed; attempting to restore the previous app.\n' >&2
    exit 1
fi
codesign --verify --strict "$destination"
if [[ -d "$staging/previous.app" ]]; then
    rm -r -- "$staging/previous.app"
fi
printf 'Installed: %s\nYour saved configuration is unchanged. Open the app from Finder.\n' "$destination"
