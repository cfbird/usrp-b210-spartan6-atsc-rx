#!/bin/bash
# Short equalizer netlist test: first N segments (default 3), private directory per variant (safe to run in parallel).
#   ./eqshort.sh <name> [rtl_dir] [N]
cd "$(dirname "$0")"; here=$PWD; d=$here/s_$1; N=${3:-3}; rtl=$(realpath "${2:-../../rtl}")
mkdir -p $d/vec; cp ../eq/tb_equalizer_net.v $d/tb.v; echo "$N $N" > $d/vec/count.txt
head -n $((N*833)) ../eq/vec/in_segs.hex > $d/vec/in_segs.hex; cp ../eq/vec/exp_out.hex $d/vec/
RTL=$rtl ./net.sh s_$1/build $d/tb.v tb_equalizer "" equalizer > $d/result.txt 2>&1
n=$(grep -c 'out_soft=' $d/build.log 2>/dev/null); echo "$1: $(grep -cE 'out_soft=' w_s_$1/build/sim.log) sample errors (printed, capped at 30); $(grep -E 'PASS|FAIL: [0-9]+ errors' w_s_$1/build/sim.log | head -1)"
