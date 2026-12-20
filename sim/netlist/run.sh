#!/bin/bash
# Post-synthesis simulation of the sample-rate chain: XST netlists against the model vectors.  run.sh [nsamples]
A=("$@"); cd "$(dirname "$0")"; set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
[ -f "$HOME/compat_lib/libflexlm_eth0_fix.so" ] && export LD_PRELOAD="$HOME/compat_lib/libflexlm_eth0_fix.so"
N=${A[0]:-20000}
for m in rrc_fir fpll dcagc; do
  mkdir -p $m; echo "verilog work ../../../rtl/$m.v" > $m/p.prj
  echo "run -ifn p.prj -ofn o -ofmt NGC -p xc6slx150-3fgg484 -top $m -opt_mode Speed -opt_level 2 -register_balancing Yes -iobuf NO -vlgincdir {../../../rtl}" > $m/o.xst
  (cd $m && xst -ifn o.xst -ofn o.syr >/dev/null 2>&1 && netgen -sim -ofmt verilog -w o.ngc $m.v >/dev/null 2>&1) || { echo "synth $m failed"; exit 2; }
done
(cd ../fe && g++ -O2 -std=c++17 gen_fe.cpp -o vec/gen && ./vec/gen ../../captures/ch15_2sps.sc16 $N) || exit 2
cp ../fe/tb_chain.v .; mkdir -p vec; cp ../fe/vec/{in,rrc,pll,agc}.hex ../fe/vec/count.txt vec/
{ for m in rrc_fir fpll dcagc; do echo "verilog work $m/$m.v"; done; echo "verilog work tb_chain.v"; echo "verilog work $XILINX/verilog/src/glbl.v"; } > sim.prj
# netlists come out of reset only after the simulated global set/reset (100 ns)
echo "run all; quit" > run.tcl
fuse --nodebug -L unisims_ver -L unimacro_ver -prj sim.prj -o tbn work.tb_chain work.glbl > fuse.log 2>&1 || { grep ERROR fuse.log | head; exit 2; }
./tbn -tclbatch run.tcl -log isim.log >/dev/null 2>&1
grep -E 'mismatch|errors|RESULT' isim.log | tail -10
