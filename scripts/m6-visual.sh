#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
export ZAFE_M1_COMPARE=1 ZAFE_M2_COMPARE=1 ZAFE_M3_COMPARE=1 ZAFE_M4_COMPARE=1 ZAFE_M4_ALL_THEMES=1 ZAFE_M5_COMPARE=1
mkdir -p .build
capture() {
    export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
    export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
    swift test --disable-sandbox --no-parallel --cache-path .build/cache \
        --filter 'compare(QuickHosts|Library|Settings|Translation|CaptureControls)'
}
# Rebuild the last Web-capable revision in an isolated tree without changing HEAD.
if [[ $# == 0 ]]; then
    archive="$(mktemp -d "$root/.build/m6-reference.XXXXXX")"
    echo "Reference: $archive/.build"
    git archive 7111918cdcf2f513286981bf14d75471b3852418 | tar -x -C "$archive"
    (cd "$archive" && capture)
    reference="$archive/.build"
else
    reference="$(cd "$1" && pwd)"
fi
capture
ZAFE_REFERENCE="$reference" swift test --disable-sandbox --no-parallel --cache-path .build/cache \
    --skip-build --filter compareHistoricalSnapshots
