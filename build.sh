#!/bin/bash
# Builds "Echo Library.app".
#
#   ./build.sh                     puts the app into ~/Applications
#   ./build.sh "/some/folder"      puts it somewhere else
#
# It needs Xcode. The app runs on Macs with Apple chips and with Intel chips. Set ARCHS="arm64" to build faster for one kind only.
set -euo pipefail

source="$(cd "$(dirname "$0")" && pwd)"
target="${1:-$HOME/Applications}"
name="Echo Library.app"

# Everything is built in a temporary folder: on exFAT drives macOS adds hidden files that would break the signature.
work="$(mktemp -d)"
new="$target/.$name.new"
trap 'rm -rf "$work" "$new"' EXIT
app="$work/$name"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Fonts" "$target"

# Without this, Swift would remember from an earlier build whether there are rules in Sources/MyRules.
options=(--manifest-cache none --package-path "$source" --scratch-path "${SCRATCH:-$HOME/Library/Caches/echo-library-build}" --configuration release --product EchoLibrary)
for arch in ${ARCHS:-arm64 x86_64}; do options+=(--arch "$arch"); done
swift build "${options[@]}"
cp "$(swift build "${options[@]}" --show-bin-path)/EchoLibrary" "$app/Contents/MacOS/"

cp "$source/Resources/Info.plist" "$app/Contents/"
cp "$source/Resources/AppIcon.icns" "$source/Resources/themes.json" "$app/Contents/Resources/"
cp "$source"/Resources/Fonts/Inter-* "$app/Contents/Resources/Fonts/"

# The program must not contain the folders of the person who built it.
strip -S "$app/Contents/MacOS/EchoLibrary" 2> /dev/null
if grep -aqF "$HOME/" "$app/Contents/MacOS/EchoLibrary"; then
    echo "The finished program contains the name of your home folder. It was not installed." >&2
    exit 1
fi

xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

# The old version stays until the whole new one is there, for example when the disk is full.
rm -rf "$new"
cp -R "$app" "$new"
rm -rf "$target/$name"
mv "$new" "$target/$name"
echo "Built $target/$name"
