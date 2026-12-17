# Architecture — SpectraCore-Z7

## Block diagram (logical view)

```
                        ┌─────────────────────────────────────────────────┐
                        │                 Zybo Z7-20 (PL)                  │
                        │                                                   │
   XADC (opt.) ─────▶  ─┤                                                   │
                        │   ┌─────────┐                                     │
   signal_generator ───▶├──▶│ 2:1 MUX │                                     │
   (internal DDS)       │   └────┬────┘                                     │
                        │        ▼                                          │
                        │   ┌──────────────┐                                │
                        │   │ hanning_wnd  │  (streaming, 2-cycle pipe)     │
                        │   └──────┬───────┘                                │
                        │          ▼                                        │
                        │   ┌──────────────┐                                │
                        │   │ collect_buf  │  (256-sample FIFO)             │
                        │   └──────┬───────┘                                │
                        │          ▼  (start pulse)                         │
                        │   ┌──────────────┐    ┌─────────────┐             │
                        │   │ fft_radix2   │◀──▶│ butterfly   │             │
                        │   │  (8-stage    │    │ (3-cyc lat) │             │
                        │   │   iterative) │    └─────────────┘             │
                        │   └──────┬───────┘      ▲                         │
                        │          │              │                         │
                        │          │     ┌────────┴─────┐                   │
                        │          │     │ twiddle_rom  │                   │
                        │          │     │   (128 pts)  │                   │
                        │          │     └──────────────┘                   │
                        │          ▼                                        │
                        │   ┌──────────────┐                                │
                        │   │ fft BRAM     │  (256 × 32-bit)                │
                        │   │ dual-port    │                                │
                        │   └──────┬───────┘                                │
                        │          ▼ (bit-reversed read)                    │
                        │   ┌──────────────┐                                │
                        │   │ magnitude²   │  (2-cycle pipe)                │
                        │   └──────┬───────┘                                │
                        │          ▼                                        │
                        │   ┌──────────────┐                                │
                        │   │ spectrum_buf │  (256 × 32-bit, dual-port)     │
                        │   └──────┬───────┘                                │
                        │          │                                        │
                        │          ▼                                        │
                        │   ┌──────────────────────────────────────┐        │
                        │   │          axi4lite_ctrl               │        │
                        │   │  CTRL / STATUS / CONFIG / SPECTRUM   │        │
                        │   └───────────────┬──────────────────────┘        │
                        │                   ▲                               │
                        │                   │ AXI4-Lite                     │
                        │        ┌──────────┴──────────┐                    │
                        │        │  AXI SmartConnect    │                   │
                        │        └──────────┬──────────┘                    │
                        │                   │                               │
                        │                   │                               │
                        │ ┌────────────────────────────────────────────┐    │
                        │ │ PS7 (ARM Cortex-A9)                        │    │
                        │ │   Linux + PYNQ Overlay                     │    │
                        │ │   FastAPI backend                          │    │
                        │ └──────────────┬─────────────────────────────┘    │
                        │                │ Ethernet                         │
                        └────────────────┼──────────────────────────────────┘
                                         │
                                         ▼
                                 ┌──────────────────┐
                                 │ Next.js frontend │
                                 │  (user browser)  │
                                 └──────────────────┘
```

## Data flow timing (one typical frame)

| Phase | Duration | Description |
|---|---|---|
| Collection | 2.56 µs | 256 samples @ 100 MHz |
| FFT execution | ~54 µs | 8 stages × 128 butterflies × 5 cyc/butterfly + overhead |
| Readout + magnitude | ~2.5 µs | 256 bins × 3 cyc read+mag |
| AXI read of 256 bins (ARM) | ~5 µs | Sequential AXI-Lite transactions |
| **Total** | **~64 µs** | → ~15 000 FFT/s theoretical |

At 30 FPS (33 ms per frame) there is ample headroom; the real bottleneck is JSON encoding and WebSocket transport, not the FFT itself.

## Resource budget

| Resource | Estimated usage |
|---|---|
| BRAM 36 Kb | 2 (fft buffer, spectrum buffer) + 1 (twiddle) + ~0.5 (window coefs) ≈ 4 |
| DSP48 | 4 (complex_mult) + 2 (mag²: I² + Q²) + 1 (window mult) = 7 |
| LUTs | ~2500 est. (FSMs + AXI slave + control) |
| FFs | ~2000 est. |

Available on `xc7z020`: 140 BRAM, 220 DSP48, 53 200 LUTs → PL utilization ≈ **3–5 %**. Ample headroom for the Phase 2 extensions (parallel SpectraArray).

## AXI register map

See `rtl/axi4lite_ctrl.vhd` for the source of truth.

| Offset | Name | Access | Description |
|---|---|---|---|
| 0x000 | CTRL | RW | bit[0]=start, bit[1]=sig_gen_mode, bit[2]=soft_reset |
| 0x004 | STATUS | RO | bit[0]=busy, bit[1]=last_done (clear-on-read) |
| 0x008 | CONFIG | RW | phase_inc[31:0] for DDS |
| 0x00C | FRAME_CNT | RO | count of completed FFTs |
| 0x400 + 4·k | SPECTRUM[k] | RO | 256 power bins, k ∈ [0, 255] |

Slave base address in the block design: `0x4000_0000`, 4 KB range.

## Module dependencies (compile order)

1. `hanning_coeffs_pkg.vhd`, `twiddle_coeffs_pkg.vhd` (generated packages)
2. `hanning_window.vhd`, `twiddle_rom.vhd`, `signal_generator.vhd`, `magnitude_sqr.vhd`, `spectrum_buffer.vhd`
3. `complex_mult.vhd`
4. `butterfly.vhd` (uses `complex_mult`)
5. `fft_radix2.vhd` (uses `butterfly` + `twiddle_rom`)
6. `axi4lite_ctrl.vhd`
7. `spectracore_top.vhd` (integrates everything)
