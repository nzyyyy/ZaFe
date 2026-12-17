#!/bin/bash
# bash scripts/quick-spike.sh [compare|demo|bench]
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
run_panel() {
    ZAFE_SPIKE="$1" ZAFE_ROWS="$2" swift test -c release --disable-sandbox \
        --no-parallel --cache-path .build/cache --filter NativeQuickSpike "${@:3}"
}
case "${1:-compare}" in
    demo) run_panel demo "${ZAFE_ROWS:-8}" ;;
    compare|bench)
        run_panel web 8
        run_panel swift 8 --skip-build
        {
            echo '<!doctype html><meta charset="utf-8"><title>ZaFe 快捷面板对照</title>'
            echo '<style>body{font:16px system-ui;background:#ddd;color:#222;width:950px;margin:auto}header{position:sticky;top:0;display:flex;background:#ddd}b{width:476px;padding:12px;text-align:center}img{width:466px;margin-right:8px}</style>'
            echo '<header><b>现版 WebKit</b><b>原生 SwiftUI + AppKit</b></header>'
            for theme in native paper graphite comic pixel geometry collage blueprint deco; do
                echo "<h3>$theme</h3><img src='$theme-web.png' alt='WebKit $theme'><img src='$theme-swift.png' alt='SwiftUI $theme'>"
            done
        } > .build/quick-spike/index.html
        if [[ ${1:-compare} == bench ]]; then
            for size in 1000 10000; do
                for mode in web swift; do
                    run_panel "$mode" "$size" --skip-build
                done
            done
        fi
        ;;
    *) echo "Usage: bash scripts/quick-spike.sh [compare|demo|bench]" >&2; exit 2 ;;
esac
