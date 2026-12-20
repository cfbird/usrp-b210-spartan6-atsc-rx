#!/usr/bin/env python3
"""Record sc16 at the receiver's real input rate (2 x symbol rate) with the stock image.  usage: gain secs out.sc16"""
import sys, os, numpy as np
from gnuradio import gr, blocks, uhd
rate = 2 * 4.5e6 / 286 * 684
gain, secs, out = float(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
u = uhd.usrp_source("%s,master_clock_rate=%f" % (os.environ.get("B210_ARGS", "type=b200"), rate),
                    uhd.stream_args(cpu_format="sc16", otw_format="sc16", channels=[0]))
u.set_samp_rate(rate); u.set_center_freq(479e6, 0); u.set_gain(gain, 0); u.set_bandwidth(7e6, 0); u.set_antenna("TX/RX", 0)
tb = gr.top_block(); sink = blocks.file_sink(gr.sizeof_short * 2, out)
tb.connect(u, blocks.head(gr.sizeof_short * 2, int(rate * (secs + 0.2))), sink); tb.run(); sink.close()
x = np.fromfile(out, np.int16)[int(rate * 0.2) * 2:]; x.tofile(out)
print(f"rate {u.get_samp_rate():.1f}, {len(x)//2} samples, peak {np.abs(x).max()} of 32767, rms {np.sqrt(np.mean(x.astype(float)**2)):.0f}")
