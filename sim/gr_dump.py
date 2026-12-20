#!/usr/bin/env python3
"""Run the gr-dtv chain block by block and dump every stage (golden vectors)."""
import sys, os
from gnuradio import gr, blocks, dtv, filter, analog
from gnuradio.dtv.atsc_rx_filter import atsc_rx_filter
cap, out = sys.argv[1], sys.argv[2]; os.makedirs(out, exist_ok=True)
sym = 4.5e6/286*684; rate = sym*1.1
tb = gr.top_block()
src = blocks.file_source(gr.sizeof_gr_complex, cap)
chain = [("filt", atsc_rx_filter(rate, 1.1)), ("fpll", dtv.atsc_fpll(sym*1.1)),
         ("dcr", filter.dc_blocker_ff(4096)), ("agc", analog.agc_ff(1e-5, 4.0)),
         ("sync", dtv.atsc_sync(sym*1.1)), ("fsc", dtv.atsc_fs_checker()),
         ("eq", dtv.atsc_equalizer()), ("vit", dtv.atsc_viterbi_decoder()),
         ("dei", dtv.atsc_deinterleaver()), ("rsd", dtv.atsc_rs_decoder()),
         ("der", dtv.atsc_derandomizer())]
def sink(blk, port, name):
    size = blk.output_signature().sizeof_stream_item(port) if hasattr(blk, "output_signature") else gr.sizeof_gr_complex
    s = blocks.file_sink(size, f"{out}/{name}.bin"); tb.connect((blk, port), s); print(name, size)
prev = src; two = False
for name, b in chain:
    tb.connect((prev, 0), (b, 0))
    if two and name not in ("sync", "fsc"): tb.connect((prev, 1), (b, 1))
    sink(b, 0, name)
    if name in ("fsc", "eq", "vit", "dei", "rsd"):
        sink(b, 1, name + "_pl"); two = True
    prev = b
tb.run()
