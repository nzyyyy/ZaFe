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
        mkdir -p .build/quick-spike
        exec > >(tee .build/quick-spike/samples.log) 2>&1
        date
        git rev-parse HEAD
        sw_vers
        sysctl -n hw.model
        pmset -g batt
        defaults read -g AppleInterfaceStyle 2>/dev/null || echo "Light"
        run_panel web 8
        run_panel swift 8 --skip-build
        run_panel windows 8 --skip-build
        {
            echo '<!doctype html><meta charset="utf-8"><title>ZaFe 快捷面板对照</title>'
            echo '<style>body{font:16px system-ui;background:#ddd;color:#222;width:1430px;margin:auto}header{position:sticky;top:0;display:flex;background:#ddd}b{width:476px;padding:12px;text-align:center}img{width:466px;margin-right:8px}</style>'
            echo '<header><b>现版 WebKit</b><b>原生 SwiftUI + AppKit</b><b>差异定位</b></header>'
            for theme in native paper graphite comic pixel geometry collage blueprint deco mixed ocr empty; do
                echo "<h3>$theme</h3><img src='$theme-web.png' alt='WebKit $theme'><img src='$theme-swift.png' alt='SwiftUI $theme'><img src='$theme-diff.png' alt='差异 $theme'>"
            done
            echo '<h2>Web 默认窗口</h2>'
            for page in quick library settings engines translation preview; do
                echo "<h3>$page</h3>"
                for theme in native paper graphite comic pixel geometry collage blueprint deco; do
                    echo "<a href='windows/$page-$theme.png'>$theme</a> "
                done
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
