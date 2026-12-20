#!/bin/bash
# synth.sh <top> <file.v>...   XST only (synthesis estimate, not place-and-route)
cd "$(dirname "$0")"; TOP=$1; shift; A=("$@"); set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
mkdir -p $TOP; : > $TOP/p.prj; for f in "${A[@]}"; do echo "verilog work ../../$f" >> $TOP/p.prj; done
printf 'run -ifn p.prj -ofn o -ofmt NGC -p xc6slx150-3fgg484 -top %s -opt_mode Speed -opt_level 2 -register_balancing Yes -vlgincdir {../../../rtl}\n' $TOP > $TOP/o.xst
(cd $TOP && xst -ifn o.xst -ofn o.syr >/dev/null 2>&1)
grep -E '^ERROR|Number of Slice Registers|Number of Slice LUTs|Number of Block RAM|DSP48A1|Minimum period|latch' $TOP/o.syr | sort | uniq -c | head -20
