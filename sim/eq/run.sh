#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
mkdir -p vec

N_FIELDS="${1:-3}"
N_POST="${2:-35}"

LD_LIBRARY_PATH="" g++ -O2 -std=c++17 -Wall -Wextra -I ../../ref/gnuradio/gr-dtv/lib/atsc gen_vecs.cpp -o vec/gen_vecs.exe
LD_LIBRARY_PATH="" ./vec/gen_vecs.exe ../../captures/ch15_2sps.sc16 "$N_FIELDS" "$N_POST"

set +u
set --
[ -f "$HOME/compat_lib/libflexlm_eth0_fix.so" ] && export LD_PRELOAD="$HOME/compat_lib/libflexlm_eth0_fix.so"  # optional FlexLM shim
[ -f "$HOME/.Xilinx/Xilinx.lic" ] && export XILINXD_LICENSE_FILE="$HOME/.Xilinx/Xilinx.lic"
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
set -u

fuse --nodebug -intstyle silent -prj sim.prj -o vec/tb_equalizer.exe work.tb_equalizer
./vec/tb_equalizer.exe -tclbatch run.tcl -log vec/sim.log >/dev/null
grep -vE '^$|ISim|Simulator|INFO|This is|Time resolution|Finished|Stopped' vec/sim.log | tail -40

rm -rf isim fuse.* fuseRelaunch.cmd isim.wdb 2>/dev/null || true

if grep -q '^FAIL:' vec/sim.log; then
    echo "EQUALIZER SIMULATION FAILED"
    exit 1
fi
if ! grep -q '^PASS:' vec/sim.log; then
    echo "EQUALIZER SIMULATION DID NOT REACH PASS"
    exit 1
fi
