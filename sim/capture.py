#!/usr/bin/env python3
"""Capture ch15 IQ (sc16) from the B210 and report level/pilot."""
import sys, numpy as np
from gnuradio import gr, blocks, uhd
rate = 4.5e6/286*684*1.1
gain = float(sys.argv[1]); out = sys.argv[2]; secs = float(sys.argv[3])
u = uhd.usrp_source(__import__("os").environ.get("B210_ARGS", "type=b200"), uhd.stream_args(cpu_format="fc32", otw_format="sc16", channels=[0]))
u.set_samp_rate(rate); u.set_center_freq(479e6, 0); u.set_gain(gain, 0); u.set_antenna("TX/RX", 0)
tb = gr.top_block(); sink = blocks.file_sink(gr.sizeof_gr_complex, out)
tb.connect(u, blocks.head(gr.sizeof_gr_complex, int(rate*(secs+0.2))), sink); tb.run(); sink.close()
x = np.fromfile(out, dtype=np.complex64)
x = x[int(rate*0.2):].astype(np.complex64)
peak = float(np.max(np.abs(np.r_[x.real, x.imag])))
x.tofile(out)
n=65536
P = np.fft.fftshift(np.mean([np.abs(np.fft.fft(x[i*n:(i+1)*n]*np.hanning(n)))**2 for i in range(64)],axis=0))
f = np.fft.fftshift(np.fft.fftfreq(n, 1/u.get_samp_rate()))
db = 10*np.log10(P+1e-20)
band = db[np.abs(f)<2.5e6]; near = np.abs(f+2.690559e6)<100e3
print(f"rate {u.get_samp_rate():.1f} peak {peak:.4f} inband {np.median(band):.1f}dB "
      f"pilot {db[near].max():.1f}dB @ {f[near][db[near].argmax()]/1e3:.1f} kHz "
      f"guard {np.median(db[np.abs(f)>3.3e6]):.1f}dB ripple p5-p95 {np.percentile(band,95)-np.percentile(band,5):.1f}dB")
