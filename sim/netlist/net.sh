#!/bin/bash
A=("$@"); cd "$(dirname "$0")"; set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
[ -f "$HOME/compat_lib/libflexlm_eth0_fix.so" ] && export LD_PRELOAD="$HOME/compat_lib/libflexlm_eth0_fix.so"
name=${A[0]}; tbf=$(realpath "${A[1]}"); tbm=${A[2]}; defs=${A[3]}; rtl=$(realpath "${RTL:-../../rtl}"); W=$PWD/w_$name
mkdir -p $W; : > $W/all.prj
for m in "${A[@]:4}"; do
  mkdir -p $W/$m; echo "verilog work $rtl/$m.v" > $W/$m/p.prj
  echo "run -ifn p.prj -ofn o -ofmt NGC -p xc6slx150-3fgg484 -top $m -opt_mode Speed -opt_level 2 -register_balancing Yes -iobuf NO -vlgincdir {$rtl}" > $W/$m/o.xst
  (cd $W/$m && xst -ifn o.xst -ofn o.syr >/dev/null 2>&1 && netgen -sim -ofmt verilog -w o.ngc $m.v >/dev/null 2>&1) || { echo "synth $m failed"; exit 2; }
  echo "verilog work $W/$m/$m.v" >> $W/all.prj
done
echo "verilog work $tbf" >> $W/all.prj; echo "verilog work $XILINX/verilog/src/glbl.v" >> $W/all.prj
echo "run all; quit" > $W/run.tcl
d=""; for x in $defs; do d="$d -d $x"; done
# run from the testbench's directory so that its vec/ paths resolve
(cd $(dirname $tbf) && fuse --nodebug $d -L unisims_ver -L unimacro_ver -prj $W/all.prj -o $W/tb work.$tbm work.glbl > $W/fuse.log 2>&1) || { grep ERROR $W/fuse.log | head -5; exit 2; }
(cd $(dirname $tbf) && $W/tb -tclbatch $W/run.tcl -log $W/sim.log >/dev/null 2>&1)
grep -E 'mismatch|errors|wrong|^pass|PASS|FAIL' $W/sim.log | tail -8
