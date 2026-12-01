#!/bin/bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "$0")" && pwd)
output_dir=${1:-"$project_dir"}
machine_arch=$(uname -m)
stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/lamp.XXXXXXXX")
trap 'rm -rf -- "$stage_dir"' EXIT

plist="$project_dir/Info.plist"
app_name="$(plutil -extract CFBundleName raw -o - "$plist").app"
executable=$(plutil -extract CFBundleExecutable raw -o - "$plist")
icon_file=$(plutil -extract CFBundleIconFile raw -o - "$plist")
app="$stage_dir/$app_name"
module_cache="$stage_dir/module-cache"
mkdir -p -- "$app/Contents/MacOS" "$app/Contents/Resources" "$output_dir" "$module_cache"
cp -- "$plist" "$app/Contents/Info.plist"
cp -- "$project_dir/Assets/$icon_file" "$app/Contents/Resources/$icon_file"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -O \
    -module-cache-path "$module_cache" \
    -target "$machine_arch-apple-macosx14.0" \
    -module-name "$executable" "$project_dir"/Sources/*.swift \
    -o "$app/Contents/MacOS/$executable"

codesign --force --sign - "$app"
codesign --verify --strict "$app"
ditto "$app" "$output_dir/$app_name"
printf '%s\n' "$output_dir/$app_name"
