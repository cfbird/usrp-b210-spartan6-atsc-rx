#!/usr/bin/env python3
"""Impaired variants of a real capture -> model receiver -> pass/fail.  usage: stress.py [rx_binary] [case ...]"""
import sys, os, subprocess, numpy as np
from concurrent.futures import ThreadPoolExecutor
from scipy.signal import resample_poly
here = os.path.dirname(os.path.abspath(__file__)); cap = here + "/../captures"; out = cap + "/stress"; os.makedirs(out, exist_ok=True)
FS = 2 * 4.5e6 / 286 * 684; PKT = FS / 2 / 832 * 312 / 313            # samples/s, TS packets/s
base = np.fromfile(cap + "/ch15_2sps.sc16", np.int16).astype(np.float32).view(np.complex64)
dur = len(base) / FS

def ghost(x, us, db, deg=0.0):
    d = int(round(abs(us) * 1e-6 * FS)); g = 10 ** (db / 20) * np.exp(1j * np.radians(deg))
    y = x.copy()
    if us > 0: y[d:] += g * x[:-d]          # post-echo
    else: y[:-d] += g * x[d:]               # pre-echo
    return y
def ppm(x, p): return resample_poly(x, 1000000 // 100, (1000000 + p) // 100).astype(np.complex64)
def drop(x, ms):
    y = x.copy(); a = int(1.0 * FS); y[a:a + int(ms * 1e-3 * FS)] = 0; return y
def noise(x, snr):
    p = np.mean(np.abs(x) ** 2) * 10 ** (-snr / 10) * 2      # snr in the 10.76 MHz symbol band
    r = np.random.default_rng(1)
    return x + (np.sqrt(p / 2) * (r.standard_normal(len(x)) + 1j * r.standard_normal(len(x)))).astype(np.complex64)
def cfo(x, hz): return x * np.exp(2j * np.pi * hz / FS * np.arange(len(x))).astype(np.complex64)

# name: (maker, seconds allowed to (re)acquire, outage seconds)
CASES = {
 "clean": (lambda: base, 0.3, 0),
 "drop1ms": (lambda: drop(base, 1), 0.7, 0.001), "drop50ms": (lambda: drop(base, 50), 0.7, 0.05),
 "drop500ms": (lambda: drop(base, 500), 0.8, 0.5),
 "ppm+100": (lambda: ppm(base, 100), 0.5, 0), "ppm-100": (lambda: ppm(base, -100), 0.5, 0),
 "ppm+30": (lambda: ppm(base, 30), 0.5, 0),
 "cfo+50k": (lambda: cfo(base, 50e3), 0.5, 0), "cfo-50k": (lambda: cfo(base, -50e3), 0.5, 0),
 "level-30dB": (lambda: base * 0.0316, 0.5, 0), "level+6dB": (lambda: base * 2.0, 0.5, 0),
 "snr18": (lambda: noise(base, 18), 0.5, 0),
 "post8us-6dB": (lambda: ghost(base, 8, -6), 1.0, 0), "post8us-6dB-90": (lambda: ghost(base, 8, -6, 90), 1.0, 0),
 "pre2us-6dB": (lambda: ghost(base, -2, -6), 1.0, 0), "post2us-10dB": (lambda: ghost(base, 2, -10, 140), 0.7, 0),
 "post15us-10dB": (lambda: ghost(base, 15, -10), 1.0, 0), "post0.2us-6dB": (lambda: ghost(base, 0.2, -6, 180), 0.7, 0),
}

def run(name):
    make, acq, outage = CASES[name]
    x = make()
    iq = f"{out}/{name}.sc16"; ts = f"{out}/{name}.ts"
    np.clip(np.round(x.view(np.float32)), -32768, 32767).astype(np.int16).tofile(iq)
    subprocess.run([rx, iq, ts], stderr=subprocess.DEVNULL, timeout=900)
    d = np.fromfile(ts, np.uint8); n = len(d) // 188; p = d[:n * 188].reshape(n, 188)
    bad = p[:, 1] >> 7
    clean = int(n - bad.sum()); need = int((len(x) / FS - acq - outage) * PKT)
    tail = bad[-int(0.5 * PKT):] if n else np.array([1])
    ok = clean >= need and tail.mean() < 0.005 and n <= int(len(x) / FS * PKT) + 400
    os.remove(iq); os.remove(ts)
    return name, ok, f"clean {clean:6d} (need {need:6d})  TEI in last 0.5 s of output {100*tail.mean():6.2f}%"

if __name__ == "__main__":
    args = sys.argv[1:]
    rx = os.path.abspath(args.pop(0)) if args else here + "/rx"
    fails = 0
    with ThreadPoolExecutor(6) as ex:
        for name, ok, msg in ex.map(run, args or CASES):
            fails += not ok; print(f"{'PASS' if ok else 'FAIL'} {name:16s} {msg}", flush=True)
    print(f"{fails} failing"); sys.exit(1 if fails else 0)
