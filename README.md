# ATSC 1.0 (8VSB) receiver for the USRP B210 (Spartan-6 XC6SLX150)

Complex baseband in, MPEG transport stream out, all in FPGA logic.

> **Status: it decodes live off-air TV on a real B210.** Ten minutes on RF channel 15 (479 MHz): 7,726,979 transport
> packets, 50 uncorrectable (the count did not move after start-up), host program at **6 % of one CPU core**.
> Echo and weak-signal performance has only been measured in simulation.

This replaces an earlier design in this repository (tag `legacy-tier3`), whose README claimed a working receiver.
It was not one: see [What was wrong with the previous design](#what-was-wrong-with-the-previous-design).

## Status

| Piece | State |
|---|---|
| Integer reference model (C++) | done; passes golden comparison and 18 stress cases |
| Verilog receiver (`rtl/atsc_rx_top.v`) | done; bit-exact with the model in ISim |
| B210 (UHD 4.9.0.1) image | builds, meets timing at 100 MHz |
| Live reception on hardware | works (receive only, one location) |
| Echoes and weak signal on hardware | **not tested** under controlled conditions |

## Running it

Receive only: this image has **no transmit chain**, and only RX channel 0 works. It is for the B210
(XC6SLX150), not the B200. Nothing is flashed; the B210 loads its FPGA over USB each time.

```sh
fpga/b210/build.sh                 # clones UHD v4.9.0.1, patches it, builds build/usrp_b210_atsc.bin (35-45 min)
cd host && g++ -O2 -std=c++17 atsc_b210_rx.cpp -o atsc_b210_rx -luhd
./atsc_b210_rx --fpga ../build/usrp_b210_atsc.bin --freq 479e6 --gain 36 --port 1234   # MPEG-TS on UDP 127.0.0.1:1234
mpv udp://127.0.0.1:1234           # watch it (second terminal); in mpv, `_` changes program
./scan_channels.sh                 # scan RF 2-36: which channels lock and decode
./restore_stock.sh                 # reload the stock UHD image
```

`scan_channels.sh [gain] [seconds] [channels...]` tunes each US RF channel (2-36 by default) in turn and prints whether the receiver
locks and how many packets are bad, so you can see what your antenna and location can receive. It is receive only.

`--ts out.ts` also writes the stream to a file; `--raw out.sc16` turns the receiver off and records I/Q instead.
The build script fails, and renames the bitstream, if timing is not met.

## Signal chain

```
21.524476 MSps I/Q (2 samples/symbol)
  -> rrc_fir x2     65-tap matched filter
  -> fpll           pilot carrier loop (CORDIC), real part only; loop narrows after field sync
  -> dcagc          pilot DC removal, AGC
  -> seg_sync       cubic interpolator, segment sync, timing loop with a +/-120 ppm acquisition sweep
  -> field_sync     PN511/PN63 detection with flywheel
  -> equalizer      128 feed-forward (80 ahead) + 192 decision-feedback taps, delayed LMS
  -> trellis_dec    12-way 4-state decoder, register-exchange traceback
  -> deint          52-branch convolutional byte deinterleaver
  -> rs_dec         Reed-Solomon (207,187,t=10)
  -> derand         derandomiser, 0x47 insertion, transport-error bit
188-byte MPEG-TS packets (19.39 Mbit/s)
```

One 100 MHz clock. Input samples must be at least 4 clocks apart.

## Test results

Test signal: RF channel 15 (479 MHz), received off air with a B210, about 3 s per capture. Captures are not
published (they contain broadcast programming); `sim/capture.py` makes your own.
Golden reference: the GNU Radio 3.10.12 `gr-dtv` ATSC receiver.

### Model against GNU Radio

| Measure | Capture A | Capture B |
|---|---|---|
| Clean GNU Radio packets missing from model output (in order) | 0 of 17,584 | 0 of 9,639 |
| Uncorrectable packets, total | 47 of 38,424 (0.12 %) | 47 of 38,424 (0.12 %) |
| Uncorrectable after the first 10 % | 0 | 0 |

- The model converges in about 0.1 s. `gr-dtv` took about 1.4 s on capture A, which is why it has fewer clean packets.
- GNU Radio's first 15-16 "clean" packets are the descrambler sequence of all-zero start-up buffers, not broadcast
  data; `model/report.py` excludes them.
- Error-correction stages fed with GNU Radio's equaliser output: 0 of 16,446 transport packets differ;
  RS corrected 9,579 bytes; 2,000/2,000 injected 1-10 error blocks fixed, 2,000/2,000 11-error blocks flagged.

### Model stress cases (`model/stress.py`, impairments added to capture A)

"Clean" = packets without the transport-error bit; "need" allows for acquisition and outage time.

| Case | Impairment | Clean / need | Errors, last 0.5 s |
|---|---|---|---|
| clean | none | 38,377 / 34,813 | 0.00 % |
| drop1ms | 1 ms of zeros | 38,190 / 29,643 | 0.00 % |
| drop50ms | 50 ms of zeros | 36,623 / 29,011 | 0.00 % |
| drop500ms | 500 ms of zeros | 31,631 / 21,919 | 0.00 % |
| ppm+100 / ppm-100 | sample clock offset | 38,377 / 32,231 | 0.00 % |
| ppm+30 | sample clock offset | 38,377 / 32,235 | 0.00 % |
| cfo+50k / cfo-50k | carrier offset | 38,377 / 32,235 | 0.00 % |
| level-30dB / level+6dB | input level | 38,377 / 32,235 | 0.00 % |
| snr18 | added noise, 18 dB | 38,377 / 32,235 | 0.00 % |
| post8us-6dB | echo +8 us, -6 dB | 38,066 / 25,788 | 0.00 % |
| post8us-6dB-90 | same, 90 degrees | 38,065 / 25,788 | 0.00 % |
| pre2us-6dB | pre-echo -2 us, -6 dB | 34,715 / 25,788 | **0.26 %** (least margin; limit 0.5 %) |
| post2us-10dB | echo +2 us, -10 dB | 38,377 / 29,656 | 0.00 % |
| post15us-10dB | echo +15 us, -10 dB | 38,376 / 25,788 | 0.00 % |
| post0.2us-6dB | echo +0.2 us, -6 dB, inverted | 38,377 / 29,656 | 0.00 % |

These are static, single synthetic echoes on one real capture. Moving echoes, several echoes at once, adjacent
channel interference and weak real signals are **untested**.

### RTL simulation (ISE 14.7 ISim), bit-exact against the model

| Test | Scope | Result |
|---|---|---|
| `sim/fe/run.sh` | rrc_fir, fpll, dcagc; both loop widths | 0 errors at every stage |
| `sim/fe/run_sync.sh` | seg_sync, field_sync; including +/-100 ppm and a reset-and-replay pass | 0 errors |
| `sim/eq/run.sh 3 35` | equalizer; 807,040 symbols, mid-run restart | 0 errors |
| `sim/backend/run.sh` | trellis to TS; 1,236 segments, also with lost data and at the fastest symbol rate | 0 errors |
| `sim/rs/run.sh` | 76 blocks: clean, 1-10 errors, 11+ errors, edge cases | pass |
| `sim/fe/run_top.sh` | whole receiver, I/Q to TS | 1,296 of 1,296 packets identical to the model |
| `sim/fe/run_b210.sh` | B210 wrapper: FIFOs, packing, restart | identical (second run from packet 60) |

### Post-synthesis netlist simulation

RTL simulation did not catch an XST mis-synthesis (below), so the synthesized netlists are simulated too
(`sim/netlist/`):

| Netlist | Result |
|---|---|
| rrc_fir, fpll, dcagc (chained) | pass |
| seg_sync, field_sync | pass |
| equalizer | 38 output segments (31,616 symbols), including training on a field sync: 0 sample errors. Too slow to run the full 807,040-symbol set; mid-run restart not covered |
| trellis_dec, deint, derand | pass (180 segments) |
| rs_dec | pass (76 blocks) |
| top-level glue, B210 wrapper, async FIFOs | **not simulated as netlists** |

### On hardware (B210, antenna on TX/RX, gain 36)

The antenna was a small **433 MHz ISM-band antenna**, not a TV antenna. It was good enough for several UHF
channels and one VHF one. Results are on RF channel 15 unless noted.

| Run | Result |
|---|---|
| 20 s | 257,733 packets, 47 uncorrectable (all in the first 49), 0 continuity errors in 248,855 checks, 0 restarts / overflows / dropped words; 3 programs; video frame decoded |
| 10 min | 7,726,979 packets, 50 uncorrectable, 0 restarts / overflows / dropped words |
| 9 min, RF 23 | 7,068,919 packets, 50 uncorrectable, 0 restarts / overflows / dropped words |
| 10 min, host load | user 11.1 s + system 28.0 s over 601 s = 6 % of one core; 18 MB memory |

Continuity counters were checked on the 20 s run only. The stream played live in `mpv` and recorded to a file with
all its programs.

A scan of RF 2-36 (`host/scan_channels.sh`, 5 s per channel, that same antenna in one position):

| Result | Channels |
|---|---|
| Decode cleanly (only start-up errors) | 5: four carry programs, one sends only null packets |
| Field sync, but (nearly) all packets bad | 8 |
| No lock | the rest |

For the four of the failing channels checked, the software model also fails on recorded I/Q (training SNR 4-14 dB,
against about 15 dB needed), so those are limited by the signal or the equalizer design, not by the FPGA
implementation. The strongest of them has about 6 dB of in-band ripple (multipath, the off-band antenna, or
both): the best candidate for improving reception. Several failing channels are VHF, where this antenna is far off
its band, so a proper antenna should be tried before drawing conclusions about the receiver.

### Resources after place-and-route (whole B210 image)

| Resource | Used | Available |
|---|---|---|
| Slice LUTs | 37,269 | 92,152 (40 %) |
| Slice registers | 31,540 | 184,304 (17 %) |
| Occupied slices | 14,174 | 23,038 (61 %) |
| DSP48A1 | 161 | 180 (89 %) |
| RAMB16 / RAMB8 | 195 / 25 | 268 / 536 |

To fit, the image drops the DUC (transmit) chain and most of the second radio.

## Findings worth knowing

- **Carrier loop bandwidth decided the echo cases.** A loop wide enough to acquire (about 13 kHz) jitters on data
  noise; with strong echoes weakening the pilot, the equaliser cannot follow. Narrowing after field sync fixed all four.
- **Decision-directed "SNR" can lie.** Random output scores about 18 dB against the nearest 8VSB level. The fault
  was only visible by comparing symbol decisions with a clean run.
- **64 equaliser taps are enough for a clean signal and nothing else.** Echoes needed 128 + 192.
- **Timing needs an acquisition sweep.** At 100 ppm the segment-sync correlator smears before it can lock.
- **ISim zero-extends `wire signed [W] w = narrow_signed;`** (seen repeatedly). Write sign extension explicitly.
- Also in Verilog: one unsigned operand (including a part-select) makes `>>>` a logical shift.

### XST can silently build a different circuit

The first image that met timing produced only bad packets, while raw I/Q recorded through the same image decoded
fine in the model. Cause: a small queue RAM written from both branches of an `if`/`else`, one branch writing a
constant, synthesized as **storing only the constant**. RTL simulation was correct; only the netlist simulation and
the hardware showed it. Fix: one write statement with a multiplexed address/data/enable (`rtl/fpll.v`,
`rtl/seg_sync.v`).

A trap in testing for it: a netlist is held in global set/reset for the first 100 ns, so a testbench that releases
reset earlier never resets the netlist at all, and every output mismatches.

### Bugs found by review, not by the tests

- Back end: readout too slow at 8 clocks/symbol (dropped a packet); spurious bytes on mid-stream reset; a
  dual-port block RAM read/write collision that behavioural simulation cannot show; a RAM that did not infer.
- Front end: stale queue entries and filter history surviving a restart.
- Model: no reacquisition after a 1 ms dropout; no lock at +/-100 ppm; failed with -6 dB echoes; pass criteria
  that accepted large amounts of corrupt output; left shifts of negative values.
- Build: the script reported success for a bitstream that failed timing.

## What was wrong with the previous design

The Reed-Solomon module only stripped parity; the "Viterbi" decoder was a level slicer; timing recovery was never
updated; field sync was never detected; the equaliser had no training; the derandomiser used the wrong sequence;
and the bitstream missed timing by 32 paths (21.6 MHz achievable). The video it appeared to produce came from GNU
Radio on the host CPU.

## Not yet tested or built

- On hardware: controlled echo and weak-signal tests, long runs beyond 10 minutes, antenna or signal loss and recovery.
- Netlist simulation of the top-level glue and the B210 wrapper.
- The clock-domain crossings in the B210 wrapper have no max-delay constraints.
- Transmit, and the second RX channel, are not available in this image.

## Reproducing

Needs Xilinx ISE 14.7 (set `XILINX_SETTINGS` to your `settings64.sh`), UHD 4.9 with headers, git, g++, Python with NumPy/SciPy,
GNU Radio 3.10.

```sh
tools/fetch_ref.sh                      # gr-dtv sources used for constants and checks
python3 sim/capture.py 36 captures/ch15.cf32 3          # your own capture (edit the frequency for your channel)
python3 sim/gr_dump.py captures/ch15.cf32 captures/stages
model/run_tests.sh                      # golden comparison + stress cases
sim/backend/run.sh ; sim/rs/run.sh ; sim/fe/run.sh ; sim/fe/run_sync.sh ; sim/eq/run.sh ; sim/fe/run_top.sh
sim/synth/synth.sh <top> rtl/<files>.v
sim/netlist/run.sh ; sim/netlist/eqshort.sh cur      # post-synthesis netlists
```

The back-end window arguments (`15600 1248` etc.) refer to segment numbers in our capture A.

## Layout

`rtl/` Verilog &middot; `fpga/b210/` UHD wrapper, patch and build script &middot; `host/` receiver program &middot; `model/` reference receiver and its tests &middot; `sim/` testbenches, capture and golden scripts
&middot; `tools/` helpers

## Credits and license

Built by the repository owner with Claude Code (Anthropic), Antigravity (Google Gemini) and Kimi Code (Moonshot AI),
which wrote and cross-reviewed parts of it. GPL-3.0-or-later: the model and RTL follow the conventions of GNU
Radio's `gr-dtv` (GPL-3.0-or-later), and some constants are generated from it.
