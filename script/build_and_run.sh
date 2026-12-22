#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source script/environment.sh
mode="${1:---run}"
configuration=release
if [[ "$mode" == "--ui-check" ]]; then exec ./script/preview.sh; fi
if [[ "$mode" == "--debug" ]]; then configuration=debug; fi
swift build --disable-sandbox -c "$configuration" --product BreezeMac
app="$PWD/dist/BreezeMac.app"
if [[ "$configuration" == debug ]]; then app="$PWD/.build/BreezeMac-Debug.app"; fi
bin="$app/Contents/MacOS/BreezeMac"
stage=$(mktemp -d "$PWD/.build/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
bundle="$stage/BreezeMac.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$stage/BreezeMac.iconset"
cp ".build/$configuration/BreezeMac" "$bundle/Contents/MacOS/"
cp Artwork/Info.plist "$bundle/Contents/"
cp Artwork/Feather.png "$bundle/Contents/Resources/"
if [[ "$configuration" == release ]]; then strip -x "$bundle/Contents/MacOS/BreezeMac"; fi
swift script/Icon.swift "$stage/BreezeMac.iconset" "$bundle/Contents/Resources/BreezeMac.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
codesign --verify --strict --verbose=2 "$bundle"
mkdir -p "$(dirname "$app")"
if [[ -e "$app" ]]; then
    # Only replace the project-local generated bundle, and never stop unrelated apps.
    [[ ! -L "$app" && "$(plutil -extract CFBundleIdentifier raw -o - "$app/Contents/Info.plist")" == app.breezemac.cleaner ]]
    if [[ "$mode" != --build ]]; then
        /usr/bin/osascript -l JavaScript -e 'function run(args){ObjC.import("AppKit");let apps=$.NSWorkspace.sharedWorkspace.runningApplications;for(let i=0;i<apps.count;i++){let a=apps.objectAtIndex(i);if(a.executableURL && ObjC.unwrap(a.executableURL.path)===args[0]){a.terminate}}}' "$bin" >/dev/null 2>&1 || true
    fi
    mv "$app" "$stage/previous.app"
fi
mv "$bundle" "$app"
echo "$app"
case "$mode" in
    --build) ;;
    --verify) open -n "$app"; sleep 2; pgrep -x BreezeMac ;;
    *) open -n "$app" ;;
esac
