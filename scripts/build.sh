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
if [[ "${ZAFE_NATIVE_M5:-0}" == 1 ]]; then
    name=ZaFe-M5
elif [[ "${ZAFE_NATIVE_M4:-0}" == 1 ]]; then
    name=ZaFe-M4
elif [[ "${ZAFE_NATIVE_M3:-0}" == 1 ]]; then
    name=ZaFe-M3
elif [[ "${ZAFE_NATIVE_M2:-0}" == 1 ]]; then
    name=ZaFe-M2
elif [[ "${ZAFE_NATIVE_M1:-0}" == 1 ]]; then
    name=ZaFe-M1
elif [[ "${ZAFE_NATIVE_M0:-0}" == 1 ]]; then
    name=ZaFe-M0
    identifier=dev.zafe.local.native-m0
    build_args+=(-Xswiftc -DNATIVE_QUICK_BASELINE)
elif [[ "${ZAFE_NATIVE_DEMO:-0}" == 1 ]]; then
    name=ZaFe-Native
    identifier=dev.zafe.local.native-demo
    build_args+=(-Xswiftc -DNATIVE_QUICK_SPIKE)
fi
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
if [[ "$name" != ZaFe && "$name" != ZaFe-M1 && "$name" != ZaFe-M2 && "$name" != ZaFe-M3 && "$name" != ZaFe-M4 && "$name" != ZaFe-M5 ]]; then
    plist="$bundle/Contents/Info.plist"
    plutil -replace CFBundleIdentifier -string "$identifier" "$plist"
    plutil -replace CFBundleName -string "$name" "$plist"
    plutil -replace CFBundleDisplayName -string "$name" "$plist"
    plutil -replace LSUIElement -bool false "$plist"
else
    if [[ "$name" == ZaFe-M1 || "$name" == ZaFe-M2 || "$name" == ZaFe-M3 || "$name" == ZaFe-M4 || "$name" == ZaFe-M5 ]]; then
        plutil -insert ZaFeNativeQuick -bool true "$bundle/Contents/Info.plist"
    fi
    if [[ "$name" == ZaFe-M2 || "$name" == ZaFe-M3 || "$name" == ZaFe-M4 || "$name" == ZaFe-M5 ]]; then
        plutil -insert ZaFeNativeLibrary -bool true "$bundle/Contents/Info.plist"
    fi
    if [[ "$name" == ZaFe-M3 || "$name" == ZaFe-M4 || "$name" == ZaFe-M5 ]]; then
        plutil -insert ZaFeNativeSettings -bool true "$bundle/Contents/Info.plist"
    fi
    if [[ "$name" == ZaFe-M4 || "$name" == ZaFe-M5 ]]; then
        plutil -insert ZaFeNativeTranslation -bool true "$bundle/Contents/Info.plist"
    fi
    if [[ "$name" == ZaFe-M5 ]]; then
        plutil -insert ZaFeNativeCaptureControls -bool true "$bundle/Contents/Info.plist"
    fi
    mkdir -p "$bundle/Contents/Resources/web"
    ditto "$project_dir/web" "$bundle/Contents/Resources/web"
    test -f "$bundle/Contents/Resources/web/index.html"
fi

swift "$project_dir/scripts/make-icon.swift" "$project_dir/Resources/IconDesign/ZaFe-AppIcon.png" "$stage_dir/AppIcon.iconset"
iconutil --convert icns "$stage_dir/AppIcon.iconset" --output "$bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$bundle/Contents/Info.plist"
codesign --force --sign "$signing_identity" --identifier "$identifier" --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
ditto "$bundle" "$project_dir/dist/$name.app"
# Refresh the bundle directory's modification date after merging its contents.
touch -m "$project_dir/dist/$name.app"
printf '\nBuilt: %s\n' "$project_dir/dist/$name.app"
