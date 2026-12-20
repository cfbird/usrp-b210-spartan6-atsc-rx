#!/bin/sh
# gr-dtv sources (GNU Radio 3.10.12.0, GPL-3.0-or-later): constants and tables used by the model and vector generators.
set -e; cd "$(dirname "$0")/.."; mkdir -p ref captures; cd ref
git clone -q --depth 1 --branch v3.10.12.0 --filter=blob:none --sparse https://github.com/gnuradio/gnuradio.git
cd gnuradio && git sparse-checkout set gr-dtv
