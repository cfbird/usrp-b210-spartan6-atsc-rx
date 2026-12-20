#!/bin/bash
# run_top.sh [nsamples] [input.sc16]  -- whole receiver RTL vs model/rx.cpp.  Passes if every RTL TS byte matches the
# model and the RTL delivers all but the last few blocks the model did (pipeline latency).
A=("$@"); cd "$(dirname "$0")"; mkdir -p vec; set --
N="${A[0]:-2600000}"; IN="${A[1]:-../../captures/ch15_2sps.sc16}"
INC="-I ../../ref/gnuradio/gr-dtv/lib/atsc"
g++ -O2 -std=c++17 $INC gen_fe.cpp -o vec/gen && ./vec/gen "$IN" 1000 >/dev/null || exit 2     # ROM files
g++ -O2 -std=c++17 $INC gen_sync.cpp -o vec/gens && ./vec/gens "$IN" 1000 >/dev/null || exit 2
cp sintab.hex ../../rtl/ 2>/dev/null
g++ -O3 -march=native -std=c++17 $INC ../../model/rx.cpp -o vec/rx || exit 2
head -c $((N * 4)) "$IN" > vec/top_in.sc16
./vec/rx vec/top_in.sc16 vec/top_ts.ts 2>/dev/null
python3 - <<'P'
import numpy as np
x = np.fromfile('vec/top_in.sc16', np.uint16).reshape(-1, 2)
open('vec/top_in.hex', 'w').write(''.join('%04x%04x\n' % (i, q) for i, q in x.tolist()))
open('vec/top_ts.hex', 'w').write(''.join('%02x\n' % b for b in open('vec/top_ts.ts', 'rb').read()))
P
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
{ for f in rrc_fir fpll dcagc seg_sync field_sync equalizer trellis_dec deint rs_dec derand atsc_backend atsc_rx_top; do echo "verilog work ../../rtl/$f.v"; done; echo "verilog work tb_top.v"; } > sim.prj
echo "run all; quit" > vec/run.tcl
fuse --nodebug -i ../../rtl -prj sim.prj -o vec/tbt work.tb_top > vec/fuse_t.log 2>&1 || { grep -E 'ERROR' vec/fuse_t.log | head; exit 2; }
./vec/tbt -tclbatch vec/run.tcl -log vec/isim_t.log >/dev/null 2>&1
grep -E '\.\.\.|mismatch|^TS ' vec/isim_t.log | tail -14
python3 - <<'P'
import sys, re
m = len(open('vec/top_ts.hex').read().split()) // 188
last = open('vec/isim_t.log').read()
r = re.search(r'TS (\d+) bytes \((\d+) packets\), (\d+) wrong, framing errors (\d+)', last)
if not r: print('RESULT: FAIL (simulation did not finish)'); sys.exit(1)
n, p, wrong, frm = map(int, r.groups())
ok = wrong == 0 and frm == 0 and p > 0 and p >= m - 36 * 12
print(f'model packets {m}, RTL packets {p}'); print('RESULT:', 'PASS' if ok else 'FAIL'); sys.exit(0 if ok else 1)
P
