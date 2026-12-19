#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
args=(-c release --disable-sandbox --no-parallel --cache-path .build/cache)
swift test "${args[@]}" --filter onePixelShiftFailsTheComparison
export ZAFE_M1_BENCH=native ZAFE_M2_BENCH=native ZAFE_M3_BENCH=native ZAFE_M4_BENCH=native ZAFE_M5_BENCH=native
for run in 1 2 3 4 5; do
  echo "Cold run $run"
  for test in QuickList Library Settings Translation CaptureDrop; do
    ZAFE_M1_DATA=cold ZAFE_M2_DATA=cold ZAFE_M3_COLD=1 ZAFE_M4_COLD=1 ZAFE_M5_COLD=1 swift test "${args[@]}" --skip-build --filter "measure$test"
  done
done
ZAFE_M1_DATA=short ZAFE_M2_DATA=short ZAFE_M3_COLD=0 ZAFE_M4_COLD=0 ZAFE_M5_COLD=0 swift test "${args[@]}" --skip-build --filter 'measure(QuickList|Library|Settings|Translation|CaptureDrop)'
ZAFE_M1_DATA=mixed ZAFE_M2_DATA=mixed swift test "${args[@]}" --skip-build --filter 'measure(QuickList|Library)'
