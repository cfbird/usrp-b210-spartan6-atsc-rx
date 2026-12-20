#!/usr/bin/env python3
"""cf32 @ 1.1*fsym -> sc16 @ 2*fsym (stands in for the AD9361 sampling at 21.524476 MSps)."""
import sys, numpy as np
from scipy.signal import resample_poly
x = np.fromfile(sys.argv[1], np.complex64)
y = resample_poly(x, 20, 11, window=("kaiser", 7.0))
np.clip(np.round(y.view(np.float32) * 32767), -32768, 32767).astype(np.int16).tofile(sys.argv[2])
