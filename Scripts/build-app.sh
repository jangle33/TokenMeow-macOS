#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Stage and verify the whole bundle before replacing only our previous build.
swift build --disable-automatic-resolution -c release --product TokenMeow
bin="$(swift build -c release --show-bin-path)"
out="$PWD/Build"
[[ ! -L "$out" ]] || { echo 'Build directory cannot be a symbolic link.' >&2; exit 1; }
mkdir -p "$out"
stage="$(mktemp -d "$out/stage.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/TokenMeow.app"
dest="$out/TokenMeow.app"
resources="$app/Contents/Resources"
mkdir -p "$resources" "$app/Contents/MacOS" "$stage/TokenMeow.iconset"
install -m 755 "$bin/TokenMeow" "$app/Contents/MacOS/TokenMeow"
exe="$app/Contents/MacOS/TokenMeow"
strip -S "$exe"
# SwiftPM may embed an absolute developer-framework search path. This bundle
# uses only system dylibs and static zstd. Remove build-host paths before signing.
otool -L "$exe" | awk 'NR > 1 && $1 !~ /^\/(System\/Library|usr\/lib)\// { exit 1 }' ||
    { echo 'Unexpected non-system dependency.' >&2; exit 1; }
otool -l "$exe" | awk '
    $1 == "cmd" { rpath = $2 == "LC_RPATH" }
    rpath && $1 == "path" && $2 ~ /^\// {
        sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print
    }
' > "$stage/absolute-rpaths"
while IFS= read -r path; do
    install_name_tool -delete_rpath "$path" "$exe"
done < "$stage/absolute-rpaths"
install -m 644 Scripts/Info.plist "$app/Contents/Info.plist"
install -m 644 Assets/OrangeNap.png LICENSE Docs/Zstandard-LICENSE.txt "$resources"
swift Scripts/Icon.swift Assets/SleepyFace.png "$stage/TokenMeow.iconset"
iconutil -c icns "$stage/TokenMeow.iconset" -o "$resources/TokenMeow.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
if [[ -e "$dest" || -L "$dest" ]]; then
    [[ ! -L "$dest" && -d "$dest" && "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == app.tokenmeow.TokenMeow ]] ||
        { echo 'Unexpected destination. Previous files left intact.' >&2; exit 1; }
    mv "$dest" "$stage/previous.app"
fi
if ! mv "$app" "$dest"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest"; fi
    exit 1
fi
printf '%s\n' "$dest"
