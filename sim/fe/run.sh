#!/bin/bash
# run.sh [nsamples]
A=("$@"); cd "$(dirname "$0")"; mkdir -p vec; set --
g++ -O2 -std=c++17 gen_fe.cpp -o vec/gen && ./vec/gen ../../captures/ch15_2sps.sc16 "${A[0]:-200000}" || exit 2
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
printf 'verilog work ../../rtl/rrc_fir.v\nverilog work ../../rtl/fpll.v\nverilog work ../../rtl/dcagc.v\nverilog work tb_chain.v\n' > sim.prj
echo "run all; quit" > vec/run.tcl
fuse -i ../../rtl -prj sim.prj -o vec/tb work.tb_chain > vec/fuse.log 2>&1 || { grep -E 'ERROR' vec/fuse.log | head; exit 2; }
./vec/tb -tclbatch vec/run.tcl -log vec/isim.log >/dev/null 2>&1
grep -E 'mismatch|errors|RESULT' vec/isim.log | tail -12
rm -rf isim fuse.* fuseRelaunch.cmd isim.wdb
grep -q 'RESULT: PASS' vec/isim.log
