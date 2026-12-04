#!/bin/bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "$0")" && pwd)
output_dir=${1:-"$project_dir"}
archs_raw=${ARCHS:-$(uname -m)}
read -r -a arch_list <<< "$archs_raw"
if (( ${#arch_list[@]} == 0 )); then
    printf 'error: ARCHS must not be empty\n' >&2
    exit 1
fi

codesign_identity=${CODESIGN_IDENTITY:-"-"}
codesign_keychain=${CODESIGN_KEYCHAIN:-""}
plist="$project_dir/Info.plist"
app_name="$(plutil -extract CFBundleName raw -o - "$plist").app"
executable=$(plutil -extract CFBundleExecutable raw -o - "$plist")
icon_file=$(plutil -extract CFBundleIconFile raw -o - "$plist")

stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/lamp.XXXXXXXX")
staged_target="$output_dir/.${app_name}.staging.$$"
trap 'rm -rf -- "$stage_dir" "$staged_target"' EXIT

app="$stage_dir/$app_name"
module_cache="$stage_dir/module-cache"
mkdir -p -- "$app/Contents/MacOS" "$app/Contents/Resources" "$output_dir" "$module_cache"
cp -- "$plist" "$app/Contents/Info.plist"
cp -- "$project_dir/Assets/$icon_file" "$app/Contents/Resources/$icon_file"

output_binary="$app/Contents/MacOS/$executable"
if (( ${#arch_list[@]} == 1 )); then
    xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -O \
        -module-cache-path "$module_cache" \
        -target "${arch_list[0]}-apple-macosx14.0" \
        -module-name "$executable" "$project_dir"/Sources/*.swift \
        -o "$output_binary"
else
    slices=()
    for arch in "${arch_list[@]}"; do
        slice="$stage_dir/$executable-$arch"
        xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library -O \
            -module-cache-path "$module_cache" \
            -target "$arch-apple-macosx14.0" \
            -module-name "$executable" "$project_dir"/Sources/*.swift \
            -o "$slice"
        slices+=("$slice")
    done
    lipo -create "${slices[@]}" -output "$output_binary"
fi

codesign_args=(--force --sign "$codesign_identity")
if [[ -n "$codesign_keychain" ]]; then
    codesign_args+=(--keychain "$codesign_keychain")
fi
codesign "${codesign_args[@]}" "$app"
codesign --verify --strict "$app"

target_app="$output_dir/$app_name"
ditto "$app" "$staged_target"
rm -rf -- "$target_app"
mv -- "$staged_target" "$target_app"
printf '%s\n' "$target_app"
