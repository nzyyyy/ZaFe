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
cp "$binary_dir/ZaFe" "$bundle/Contents/MacOS/ZaFe"
ditto "$binary_dir/ZaFe_ZaFeKit.bundle" "$bundle/Contents/Resources/ZaFe_ZaFeKit.bundle"
cp "$project_dir/Resources/Info.plist" "$bundle/Contents/Info.plist"
mkdir -p "$bundle/Contents/Resources/libwebp"
cp "$project_dir"/Sources/CWebP/{AUTHORS,COPYING,PATENTS} "$bundle/Contents/Resources/libwebp/"
swift "$project_dir/scripts/make-icon.swift" "$project_dir/Resources/IconDesign/ZaFe-AppIcon.png" "$stage_dir/AppIcon.iconset"
iconutil --convert icns "$stage_dir/AppIcon.iconset" --output "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign "$signing_identity" --identifier "$identifier" --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
rm -rf -- "$project_dir/dist/$name.app"
ditto "$bundle" "$project_dir/dist/$name.app"
touch -m "$project_dir/dist/$name.app"
printf '\nBuilt: %s\n' "$project_dir/dist/$name.app"
