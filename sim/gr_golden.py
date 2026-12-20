#!/usr/bin/env python3
"""Offline golden-reference demod with gr-dtv: cf32 file -> MPEG-TS."""
import sys, collections
from gnuradio import gr, blocks, dtv
rate = 4.5e6/286*684*1.1
tb = gr.top_block()
tb.connect(blocks.file_source(gr.sizeof_gr_complex, sys.argv[1]),
           dtv.atsc_rx(rate, 1.1), blocks.file_sink(gr.sizeof_char, sys.argv[2]))
tb.run(); del tb
d = open(sys.argv[2],'rb').read(); n = len(d)//188
tei = sum(d[i*188+1]>>7 for i in range(n)); sync = sum(d[i*188]==0x47 for i in range(n))
pids = collections.Counter(((d[i*188+1]&31)<<8)|d[i*188+2] for i in range(n))
print(f"packets {n} sync {sync} TEI {tei} ({100*tei/max(n,1):.2f}%) pids {pids.most_common(6)}")
