#!/bin/sh
set -eu
cd "$(dirname "$0")"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/clang-cache}"
swift build "$@" -c release
binary_dir="$(swift build "$@" -c release --show-bin-path)"
app="$PWD/dist/FastTask.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binary_dir/FastTask" "$app/Contents/MacOS/FastTask"
cp Info.plist "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$app"
