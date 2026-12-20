#!/bin/bash
# run.sh [first_seg] [nseg] [drop_at]   (set NO_RS=1 to test without rtl/rs_dec.v)
cd "$(dirname "$0")"; mkdir -p vec
A=("$@"); set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null; set -- "${A[@]}"   # settings64 reads $1
g++ -O2 -std=c++17 -static-libstdc++ gen_vectors.cpp -o vec/gen && ./vec/gen ../../captures/stages "${1:-15600}" "${2:-192}" ${3:-} || exit 2
{ for f in trellis_dec deint derand; do echo "verilog work ../../rtl/$f.v"; done
  [ -z "$NO_RS" ] && { echo "verilog work ../../rtl/rs_dec.v"; echo "verilog work ../../rtl/atsc_backend.v"; }
  echo "verilog work tb_backend.v"; } > sim.prj
echo "run all; quit" > vec/run.tcl
fuse ${NO_RS:+-d NO_RS} ${CPS:+-d CLKS_PER_SYM=$CPS} -prj sim.prj -o vec/tb work.tb_backend > vec/fuse.log 2>&1 || { grep -E 'ERROR|WARNING' vec/fuse.log | head; exit 2; }
./vec/tb -tclbatch vec/run.tcl -log vec/isim.log > /dev/null 2>&1
grep -vE '^$|ISim|Simulator|INFO|This is|# ' vec/isim.log | tail -25
rm -rf isim fuse.* fuseRelaunch.cmd isim.wdb 2>/dev/null
grep -q 'RESULT: PASS' vec/isim.log
