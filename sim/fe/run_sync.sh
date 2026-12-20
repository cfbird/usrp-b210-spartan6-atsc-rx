#!/bin/bash
# run_sync.sh [nsamples] [input.sc16]
A=("$@"); cd "$(dirname "$0")"; mkdir -p vec; set --
g++ -O2 -std=c++17 -I ../../ref/gnuradio/gr-dtv/lib/atsc gen_sync.cpp -o vec/gens && ./vec/gens "${A[1]:-../../captures/ch15_2sps.sc16}" "${A[0]:-1300000}" || exit 2
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
printf 'verilog work ../../rtl/seg_sync.v\nverilog work ../../rtl/field_sync.v\nverilog work tb_sync.v\n' > sim.prj
echo "run all; quit" > vec/run.tcl
fuse -i ../../rtl -prj sim.prj -o vec/tbs work.tb_sync > vec/fuse_s.log 2>&1 || { grep -E 'ERROR' vec/fuse_s.log | head; exit 2; }
./vec/tbs -tclbatch vec/run.tcl -log vec/isim_s.log >/dev/null 2>&1
grep -E 'mismatch|wrong|^pass|RESULT' vec/isim_s.log | tail -14
rm -rf isim fuse.* fuseRelaunch.cmd isim.wdb
grep -q 'RESULT: PASS' vec/isim_s.log
