#!/bin/sh
# Usage: ./run_tests.sh [capture.cf32]  -- builds, decodes, compares with gr-dtv
set -e; A=$(realpath "${1:-$(dirname "$0")/../captures/ch15.cf32}"); cd "$(dirname "$0")"
C=$A; B=${C%.cf32}
INC="-I ../ref/gnuradio/gr-dtv/lib/atsc"
[ -f "${B}_golden.ts" ] || python3 ../sim/gr_golden.py "$C" "${B}_golden.ts"
[ -f "${B}_2sps.sc16" ] || python3 resample.py "$C" "${B}_2sps.sc16"
g++ -O3 -march=native -std=c++17 $INC rx.cpp -o rx
./rx "${B}_2sps.sc16" "${B}_model.ts"
python3 report.py "${B}_model.ts" "${B}_golden.ts"
[ -n "$SKIP_STRESS" ] || [ "$C" != "$(realpath ../captures/ch15.cf32)" ] || python3 stress.py ./rx
if [ "$C" = "$(realpath ../captures/ch15.cf32)" ]; then
  g++ -O2 -std=c++17 $INC test_backend.cpp -o test_backend; ./test_backend
fi
