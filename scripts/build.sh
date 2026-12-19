#!/bin/bash
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_dir"
signing_identity="${ZAFE_SIGNING_IDENTITY:-Apple Development:}"
export CLANG_MODULE_CACHE_PATH="$project_dir/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$project_dir/dist"

name=ZaFe
identifier=dev.zafe.local
build_args=(--disable-sandbox --cache-path "$project_dir/.build/cache" --configuration release)
swift build "${build_args[@]}"
binary_dir="$(swift build --disable-sandbox --cache-path "$project_dir/.build/cache" --configuration release --show-bin-path)"
stage_dir="$(mktemp -d "$project_dir/.build/package.XXXXXX")"
trap 'rm -rf -- "$stage_dir"' EXIT
bundle="$stage_dir/ZaFe.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
executable="$bundle/Contents/MacOS/ZaFe"
dsym="$binary_dir/ZaFe.dSYM"
cp "$binary_dir/ZaFe" "$executable"
xcrun strip -S -x "$executable"
ditto "$binary_dir/ZaFe_ZaFeKit.bundle" "$bundle/Contents/Resources/ZaFe_ZaFeKit.bundle"
cp "$project_dir/Resources/Info.plist" "$bundle/Contents/Info.plist"
mkdir -p "$bundle/Contents/Resources/libwebp"
cp "$project_dir"/Sources/CWebP/{AUTHORS,COPYING,PATENTS} "$bundle/Contents/Resources/libwebp/"
swift "$project_dir/scripts/make-icon.swift" "$project_dir/Resources/IconDesign/ZaFe-AppIcon.png" "$stage_dir/AppIcon.iconset"
iconutil --convert icns "$stage_dir/AppIcon.iconset" --output "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign "$signing_identity" --identifier "$identifier" --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
app_uuid="$(xcrun dwarfdump --uuid "$executable" | awk '/^UUID:/ {print $2}')"
dsym_uuid="$(xcrun dwarfdump --uuid "$dsym" | awk '/^UUID:/ {print $2}')"
if [[ -z "$app_uuid" || "$app_uuid" != "$dsym_uuid" ]]; then
    echo "Missing or mismatched dSYM for $executable" >&2
    exit 1
fi
rm -rf -- "$project_dir/dist/$name.app" "$project_dir/dist/$name.app.dSYM"
ditto "$dsym" "$project_dir/dist/$name.app.dSYM"
ditto "$bundle" "$project_dir/dist/$name.app"
touch -m "$project_dir/dist/$name.app"
printf '\nBuilt: %s\nSymbols: %s\n' "$project_dir/dist/$name.app" "$project_dir/dist/$name.app.dSYM"
