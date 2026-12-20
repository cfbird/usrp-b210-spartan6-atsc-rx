#!/bin/bash
# B210 wrapper test.  Needs vec/top_in.hex and vec/top_ts.hex from run_top.sh.
cd "$(dirname "$0")"; set --; source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
[ -f vec/top_ts.hex ] || { echo "run ./run_top.sh first"; exit 2; }
{ for f in rrc_fir fpll dcagc seg_sync field_sync equalizer trellis_dec deint rs_dec derand atsc_backend atsc_rx_top; do echo "verilog work ../../rtl/$f.v"; done
  for f in async_fifo atsc_b210; do echo "verilog work ../../fpga/b210/$f.v"; done; echo "verilog work tb_b210.v"; } > sim.prj
echo "run all; quit" > vec/run.tcl
fuse --nodebug -i ../../rtl -prj sim.prj -o vec/tbb work.tb_b210 > vec/fuse_b.log 2>&1 || { grep ERROR vec/fuse_b.log | head; exit 2; }
./vec/tbb -tclbatch vec/run.tcl -log vec/isim_b.log >/dev/null 2>&1
grep '^run ' vec/isim_b.log
python3 - <<'P'
import sys
runs = {1: bytearray(), 2: bytearray()}
for l in open('vec/b210_ts.txt'):
    a = l.split(); runs[int(a[0])] += bytes(int(x, 16) for x in a[1:])
m = bytes(int(x, 16) for x in open('vec/top_ts.hex').read().split())
pk = lambda d: [bytes(d[i:i+188]) for i in range(0, len(d) // 188 * 188, 188)]
M = pk(m); ok = True
r1 = pk(runs[1]); exact = r1 == M[:len(r1)]
print(f'run 1: {len(r1)} packets, identical to model: {exact} (model {len(M)})'); ok &= exact and len(r1) >= len(M) - 432
# after a disable/enable the RAMs hold old data, so only the start-up packets may differ from a fresh run
r2 = pk(runs[2]); SETTLE = 60
same = r2[SETTLE:] == M[SETTLE:len(r2)]
print(f'run 2 (after disable/enable): {len(r2)} packets; identical to model from packet {SETTLE} on: {same}; '
      f'errors after packet {SETTLE}: {sum(p[1] >> 7 for p in r2[SETTLE:])}; all start 0x47: {all(p[0]==0x47 for p in r2)}')
ok &= same and len(r2) >= len(M) - 432 and all(p[0] == 0x47 for p in r2)
print('RESULT:', 'PASS' if ok else 'FAIL'); sys.exit(0 if ok else 1)
P
