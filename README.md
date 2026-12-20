# ATSC 1.0 (8VSB) receiver for the USRP B210 (Spartan-6 XC6SLX150)

Complex baseband in, MPEG transport stream out, all in FPGA logic.

> **Status: work in progress. Verified in simulation only. It has not yet run on hardware**, and it is not yet
> integrated into the B210's UHD FPGA image (no place-and-route, no bitstream).

This replaces an earlier design in this repository (tag `legacy-tier3`), whose README claimed a working receiver.
It was not one: see [What was wrong with the previous design](#what-was-wrong-with-the-previous-design).

## Status

| Piece | State |
|---|---|
| Integer reference model (C++) | done; passes golden comparison and 18 stress cases |
| Verilog receiver (`rtl/atsc_rx_top.v`) | written; blocks bit-exact with the model in ISim |
| Whole-chain RTL simulation | passes: 2.6 million I/Q samples to 1,296 transport packets, identical to the model |
| Synthesis (XST) | fits, 104 MHz estimate against a 100 MHz target |
| Place-and-route inside the B210 image | **not done** |
| On-air test on hardware | **not done** |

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
| `sim/fe/run.sh` | rrc_fir, fpll, dcagc; 200,000 samples, both loop widths | 0 errors at every stage |
| `sim/fe/run_sync.sh` | seg_sync, field_sync; 640k symbols | 0 errors |
| `sim/fe/run_sync.sh` (100 ppm input) | same, with acquisition sweep | 0 errors |
| `sim/eq/run.sh 3 35` | equalizer; 970 segments, 807,040 symbols, mid-run restart | 0 errors |
| `sim/backend/run.sh 15600 1248` | trellis to TS; 1,236 segments, 5,747 corrected bytes, 274 uncorrectable | 0 errors |
| `sim/backend/run.sh 16224 384 100` | part of a field dropped | 0 errors after resync |
| `CPS=8 sim/backend/run.sh ...` | fastest symbol rate the back end allows | 0 errors |
| `sim/rs/run.sh` | 76 blocks: clean, 1-10 errors, 11+ errors, edge cases | pass |
| `sim/fe/run_top.sh` | whole receiver, I/Q to TS | 1,296 of 1,296 packets identical to the model; 0 continuity errors in 1,185 checks |

In the whole-chain run 47 packets (all in the first 50) are flagged uncorrectable while the equaliser converges.
That run covers 0.12 s of signal and does not exercise restart.

The equaliser testbench's negative path (does the testbench fail when it should) was checked by inspection only.

### Synthesis (XST 14.7, xc6slx150-3; estimates, before place-and-route)

Whole receiver: **24,832 LUT (26 %), 12,946 FF (7 %), 111 DSP48A1 (61 %), 26 block RAM (9 %), 9.59 ns (104 MHz).**

| Module | LUT | DSP | Block RAM | Min period |
|---|---|---|---|---|
| rrc_fir (x2) | 1,406 each | 9 each | 0 | 3.4 ns |
| fpll | 3,447 | 6 | 4 | 7.8 ns |
| dcagc | 311 | 3 | 0 | 6.9 ns |
| seg_sync | 1,361 | 4 | 2 | 8.3 ns |
| field_sync | 191 | 0 | (buffer) | 6.4 ns |
| equalizer | 11,938 | 80 | 7 | 8.2 ns |
| atsc_backend (four modules below) | 4,003 | 0 | 12 | 9.0 ns |
| &nbsp;&nbsp;rs_dec | 1,874 | 0 | 1 | 7.8 ns |

The stock B210 image already uses 152 of 180 DSP slices and 190 of 268 block RAMs, so the receiver can only go
in after removing the transmit chain and second radio. That work is not done.

## Findings worth knowing

- **Carrier loop bandwidth decided the echo cases.** A loop wide enough to acquire (about 13 kHz) jitters on data
  noise; with strong echoes weakening the pilot, the equaliser cannot follow. Narrowing after field sync fixed all four.
- **Decision-directed "SNR" can lie.** Random output scores about 18 dB against the nearest 8VSB level. The fault
  was only visible by comparing symbol decisions with a clean run.
- **64 equaliser taps are enough for a clean signal and nothing else.** Echoes needed 128 + 192.
- **Timing needs an acquisition sweep.** At 100 ppm the segment-sync correlator smears before it can lock.
- **ISim zero-extends `wire signed [W] w = narrow_signed;`** (seen repeatedly). Write sign extension explicitly.
- Also in Verilog: one unsigned operand (including a part-select) makes `>>>` a logical shift.

### Bugs found by review, not by the tests

- Back end: readout too slow at 8 clocks/symbol (dropped a packet); spurious bytes on mid-stream reset; a
  dual-port block RAM read/write collision that behavioural simulation cannot show; a RAM that did not infer.
- Model: no reacquisition after a 1 ms dropout; no lock at +/-100 ppm; failed with -6 dB echoes; pass criteria
  that accepted large amounts of corrupt output; left shifts of negative values.

## What was wrong with the previous design

The Reed-Solomon module only stripped parity; the "Viterbi" decoder was a level slicer; timing recovery was never
updated; field sync was never detected; the equaliser had no training; the derandomiser used the wrong sequence;
and the bitstream missed timing by 32 paths (21.6 MHz achievable). The video it appeared to produce came from GNU
Radio on the host CPU.

## Not yet tested or built

- Integration into the UHD B210 image, the 21.524476 MSps sample path, packing TS bytes to the host, place-and-route.
- The AD9361 at 2 samples/symbol (captures were recorded at 1.1 and resampled in software).
- Reset or restart in the middle of a stream for the whole front end; watchdog behaviour in RTL.
- Host software.

## Reproducing

Needs Xilinx ISE 14.7 (set `XILINX_SETTINGS` to your `settings64.sh`), g++, Python with NumPy/SciPy, GNU Radio 3.10.

```sh
tools/fetch_ref.sh                      # gr-dtv sources used for constants and checks
python3 sim/capture.py 36 captures/ch15.cf32 3          # your own capture (edit the frequency for your channel)
python3 sim/gr_dump.py captures/ch15.cf32 captures/stages
model/run_tests.sh                      # golden comparison + stress cases
sim/backend/run.sh ; sim/rs/run.sh ; sim/fe/run.sh ; sim/fe/run_sync.sh ; sim/eq/run.sh ; sim/fe/run_top.sh
sim/synth/synth.sh <top> rtl/<files>.v
```

The back-end window arguments (`15600 1248` etc.) refer to segment numbers in our capture A.

## Layout

`rtl/` Verilog &middot; `model/` reference receiver and its tests &middot; `sim/` testbenches, capture and golden scripts
&middot; `tools/` helpers

## Credits and license

Built by the repository owner with Claude Code (Anthropic), Antigravity (Google Gemini) and Kimi Code (Moonshot AI),
which wrote and cross-reviewed parts of it. GPL-3.0-or-later: the model and RTL follow the conventions of GNU
Radio's `gr-dtv` (GPL-3.0-or-later), and some constants are generated from it.
