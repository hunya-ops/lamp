#!/bin/bash
set -euo pipefail

project_dir=$(cd -- "$(dirname -- "$0")" && pwd)
machine_arch=$(uname -m)
stage_dir=$(mktemp -d "${TMPDIR:-/tmp}/lamp-test.XXXXXXXX")
trap 'rm -rf -- "$stage_dir"' EXIT

mkdir -p -- "$stage_dir/module-cache"
xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
    -module-cache-path "$stage_dir/module-cache" \
    -target "$machine_arch-apple-macosx14.0" \
    "$project_dir/Sources/Ranking.swift" \
    "$project_dir/Tests/RankingTests.swift" \
    -o "$stage_dir/RankingTests"

"$stage_dir/RankingTests"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
    -module-cache-path "$stage_dir/module-cache" \
    -target "$machine_arch-apple-macosx14.0" \
    "$project_dir/Sources/Shortcut.swift" \
    "$project_dir/Tests/ShortcutTests.swift" \
    -o "$stage_dir/ShortcutTests"

"$stage_dir/ShortcutTests"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
    -module-cache-path "$stage_dir/module-cache" \
    -target "$machine_arch-apple-macosx14.0" \
    "$project_dir/Sources/CrashLogger.swift" \
    "$project_dir/Tests/CrashLoggerTests.swift" \
    -o "$stage_dir/CrashLoggerTests"

"$stage_dir/CrashLoggerTests"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
    -module-cache-path "$stage_dir/module-cache" \
    -target "$machine_arch-apple-macosx14.0" \
    "$project_dir"/Sources/Calculator*.swift \
    "$project_dir/Tests/CalculatorTests.swift" \
    -o "$stage_dir/CalculatorTests"

"$stage_dir/CalculatorTests"

xcrun --sdk macosx swiftc -swift-version 6 -parse-as-library \
    -module-cache-path "$stage_dir/module-cache" \
    -target "$machine_arch-apple-macosx14.0" \
    "$project_dir/Sources/AppCatalog.swift" \
    "$project_dir/Sources/Ranking.swift" \
    "$project_dir"/Sources/Calculator*.swift \
    "$project_dir/Sources/SearchController.swift" \
    "$project_dir/Tests/CatalogSearchTests.swift" \
    -o "$stage_dir/CatalogSearchTests"

"$stage_dir/CatalogSearchTests"
