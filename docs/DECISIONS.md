# DECISIONS.md — SpectraCore-Z7

Chronological log of architectural decisions, with rationale and considered alternatives.

---

## D-001 — VHDL-2008, no HLS

**Decision:** The entire core RTL (FFT, butterfly, window, AXI slave) is written in pure VHDL-2008. No HLS (Vivado HLS, Vitis HLS).

**Rationale:**
- Demonstrate low-level HDL command, not high-level synthesis workflows.
- Everything reviewable in Vivado as standard inferable RTL, without opaque intermediate IPs.
- Deterministic pipeline and resource footprint: every butterfly, every BRAM, every register visible.

**Alternative discarded:** HLS would shorten development time but hides the hardware-level decisions that this project exists to showcase.

---

## D-002 — 256-point radix-2 DIT FFT, iterative (not pipelined)

**Decision:** The FFT is an iterative engine with one shared butterfly and a dual-port BRAM of 256 × 32-bit. 8 stages × 128 butterflies per stage.

**Rationale:**
- A fully pipelined 256-point FFT would need ~8 complex multipliers (4 DSP each) = 32 DSP48 and 8 BRAM. The `xc7z020` has 220 DSP and 140 BRAM — it fits, but it would spend ~15 % of DSPs in a single block.
- For instrumentation and audio-rate signals, the iterative latency (~54 µs @ 100 MHz) is more than enough: 18 000 FFT/s maximum.
- Drastically simplifies verification (one FSM + one butterfly, exhaustively testable).

**Alternative discarded:** Streaming R2SDF pipelined (throughput of one FFT per 256 input clocks). Flagged as a candidate evolution for Phase 2.

---

## D-003 — Q1.15 fixed-point, no block floating-point

**Decision:** Internal data in Q1.15 (signed 16-bit, range [−1, 1)). Twiddle factors also Q1.15. After each butterfly the output is truncated back to 16-bit, no exponent tracking.

**Rationale:**
- Natural match with the XADC (12-bit input, left-aligned into Q1.15).
- Q1.15 precision is ≈ 5·10⁻⁵, sufficient for a 60–80 dB dynamic range in dB visualization.
- Block floating-point adds a significant FSM overhead and extra comparators.

**Accepted trade-off:** Possible saturation for high-amplitude signals. Mitigation: the internal `signal_generator` outputs ±10000 (not ±32767), leaving ~10 dB of headroom.

**Empirical characterization (bit-exact Python model of the RTL):**

| Signal | Result |
|---|---|
| DC amp=10000 | peak at bin 0, ratio 286× over the rest |
| Sine bin=4 amp=10000 | peak exactly at bin 4 |
| Random uniform ±500 | NMSE vs NumPy = 0.0000 |
| Random uniform ±1000 | NMSE = 0.0000 |
| Random uniform ±2000 | NMSE = 0.0019 |
| Random uniform ±3000 | NMSE = 0.0120 |
| Random uniform ±5000 | NMSE = 0.0840 (visible saturation) |

Rule of thumb: random signals with σ ≤ 1000 LSB are fully safe. For amplitudes > 3000 either pre-scale in software or revisit block-FP in a future revision.

---

## D-004 — 4-mult complex multiplier (not 3-mult Karatsuba)

**Decision:** `complex_mult.vhd` uses 4 DSP48 per complex multiplication: re = ac − bd, im = ad + bc.

**Rationale:**
- Karatsuba (3 mults, 5 adds) saves one DSP but introduces 17-bit pre-sums that do not pack efficiently into the DSP48.
- On `xc7z020` (220 DSPs) the saving is not critical for an iterative 256-point FFT (uses one butterfly = 4 DSPs).

---

## D-005 — Magnitude² without square root

**Decision:** The core output is `|X|² = I² + Q²` (unsigned 32-bit), not `|X| = √(I² + Q²)`.

**Rationale:**
- A `sqrt` in RTL would require CORDIC or pipelined Newton-Raphson: 10+ stages, several DSPs, significant added latency.
- For dB visualization, `20·log10(|X|) = 10·log10(|X|²)` — the software log can operate directly on the power value.

---

## D-006 — DIT with in-order input, bit-reversed output (bit-reverse on read)

**Decision:** Samples enter the FFT in natural order. The bit-reverse is applied only when the bins are read out toward the magnitude pipeline.

**Rationale:**
- The alternative (DIF with bit-reversed input) requires a permutation pre-stage or a bit-reversed-addressing FIFO at the input — significantly more complex.
- Reading bit-reversed from a 256-position BRAM is simply an XOR on the address bits, trivial.

---

## D-007 — AXI4-Lite slave, no AXI Stream + DMA

**Decision:** The ARM reads the spectrum word by word over AXI4-Lite (256 × 32-bit reads ≈ 1 µs on the ARM side).

**Rationale:**
- 1 KB of data per frame does not justify the overhead of a DMA (SmartConnect + DMA IP + interrupt wiring).
- At the 30 FPS target the sustained rate is 30 KB/s, negligible for AXI-GP at 100 MHz.
- Drastically simplifies the design and its verification.

**Future evolution:** If scaled to a 4096-point FFT with more frames per second, migrate to AXI Stream + DMA + interrupt.

---

## D-008 — Mock FPGA fallback in the backend

**Decision:** The backend's `FPGAInterface` detects PYNQ availability. If absent (dev machine, CI), it falls back to `MockFPGA`, which synthesizes plausible spectra based on `phase_inc`.

**Rationale:**
- Enables development and testing of the entire web stack without the physical board.
- CI pipelines do not require hardware.

**Guarantee:** The mock always injects a peak at `bin = round(phase_inc / 2^32 · N_FFT)`, so end-to-end tests can verify the full flow unambiguously.

---

## D-009 — WebSocket as the primary transport (not SSE, not polling)

**Decision:** The spectrum stream travels over a single-direction WebSocket from backend to frontend.

**Rationale:**
- Target 30 FPS × 1 KB = 30 KB/s continuous flow — WS is more efficient than SSE (which serializes as text).
- JSON serialization is acceptable for 256 bins (~10 KB serialized per frame, compressible with gzip).
- Keeps the door open for client → server control messages (e.g. `set_fps`).

**Alternative evaluated:** Binary WS with `Float32Array` would be 3× more compact, but JSON eases debugging via browser DevTools.

---

## D-010 — Single 100 MHz clock (FCLK_CLK0 from the PS7)

**Decision:** The entire PL runs in the `FCLK_CLK0` domain at 100 MHz. No internal CDC.

**Rationale:**
- Eliminates CDC bugs — one of the most error-prone families of issues in FPGA design.
- 100 MHz gives ~5 µs per butterfly group, 54 µs per full FFT, 18 500 FFT/s theoretical throughput.
- Sufficient for every experiment in this phase.

**If CDC becomes required** (e.g. external sampling at 50 MHz): add an asynchronous FIFO AXI-Stream.

---

## D-011 — Web dashboard kept separate from the FPGA project

**Decision:** The dashboard lives in a separate repository (not inside `spectracore-z7`), so it can be reused across later phases (SpectraCognitive, SpectraMesh, …).

**Rationale:**
- The dashboard is transversal: every core in the SpectraSwarm family will require FFT visualization.
- Keeping it separate enables independent versioning and a single Docker Compose orchestrating backend + frontend across projects.

---

## Open decisions

- **D-pending-01:** Add real XADC sampling for an audio input? Requires a board revision and a detailed study of the XADC on the Z7-20.
- **D-pending-02:** Migrate `signal_generator` to a rotational CORDIC table to support multiple simultaneous frequencies? Deferred to Phase 2.
