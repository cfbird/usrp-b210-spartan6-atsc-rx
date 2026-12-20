#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

mkdir -p vec
LD_LIBRARY_PATH="" g++ -O2 -std=c++17 -Wall -Wextra gen_vecs.cpp -o gen_vecs.exe
LD_LIBRARY_PATH="" ./gen_vecs.exe vec/blocks.hex

set +u
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
set -u

fuse -intstyle silent -prj sim.prj -o tb_rs_dec.exe work.tb_rs_dec
./tb_rs_dec.exe -tclbatch run.tcl | tee sim.log

if grep -q '^FAIL:' sim.log; then
    echo "SIMULATION FAILED"
    exit 1
fi
if ! grep -q '^PASS:' sim.log; then
    echo "SIMULATION DID NOT REACH PASS"
    exit 1
fi
