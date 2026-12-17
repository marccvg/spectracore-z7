"""bench_fft.py -- RTL FFT vs NumPy benchmark on Zybo Z7-20.

Run ON THE BOARD (via PYNQ Linux):
    sudo python3 bench_fft.py --iters 1000

Produces:
    benchmark_results.json with:
        - rtl_mean_us / rtl_std_us        (RTL FFT time)
        - numpy_mean_us / numpy_std_us    (NumPy on ARM Cortex-A9)
        - speedup                         (ratio)
        - rtl_frequency_mhz               (reported clock)
        - thermal_log                     (CPU temp during bench)

Do not run until the overlay (spectracore.bit/.hwh) is in /opt/spectracore/
and the bitstream is loaded.

Dependencies (on PYNQ):
    pip install pynq numpy psutil
"""
import argparse
import json
import os
import statistics
import sys
import time
from pathlib import Path

import numpy as np


# =============================================================================
# Register offsets (match axi4lite_ctrl.vhd)
# =============================================================================
REG_CTRL      = 0x000
REG_STATUS    = 0x004
REG_CONFIG    = 0x008
REG_FRAME_CNT = 0x00C
SPECTRUM_BASE = 0x400
N_FFT = 256


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--iters", type=int, default=1000, help="Number of FFTs to time")
    parser.add_argument("--overlay", default="/opt/spectracore/spectracore.bit",
                        help="Path to the bitstream")
    parser.add_argument("--output", default="benchmark_results.json")
    parser.add_argument("--freq-bin", type=int, default=16,
                        help="Target bin for calibration (phase_inc is derived)")
    args = parser.parse_args()

    if os.geteuid() != 0:
        print("WARN: run with sudo for /dev/mem access")

    # -------------------------------------------------------------------------
    # Setup overlay
    # -------------------------------------------------------------------------
    print(f"[*] Loading overlay: {args.overlay}")
    try:
        from pynq import Overlay, MMIO
    except ImportError:
        print("ERROR: `pynq` module not available. This script requires PYNQ Linux.")
        sys.exit(1)

    overlay = Overlay(args.overlay)
    base_addr = overlay.ip_dict.get("spectracore_top_0", {}).get("phys_addr", 0x40000000)
    print(f"[*] SpectraCore base addr: {hex(base_addr)}")
    mmio = MMIO(base_addr, 0x1000)

    # Soft reset
    mmio.write(REG_CTRL, 0x4)
    time.sleep(0.001)
    mmio.write(REG_CTRL, 0x0)

    # Configure internal signal_generator to the desired bin
    # f_bin = bin * f_clk / N_FFT ; phase_inc = 2^32 * f_bin / f_clk
    # Since f_clk cancels: phase_inc = 2^32 * bin / N_FFT
    phase_inc = int(2**32 * args.freq_bin / N_FFT)
    mmio.write(REG_CONFIG, phase_inc & 0xFFFFFFFF)
    print(f"[*] phase_inc = {hex(phase_inc)} (bin {args.freq_bin})")

    # Internal signal_gen mode
    sig_gen_mode = 1 << 1

    # -------------------------------------------------------------------------
    # RTL FFT benchmark
    # -------------------------------------------------------------------------
    print(f"[*] Running {args.iters} RTL FFTs...")

    # Warmup
    for _ in range(10):
        mmio.write(REG_CTRL, sig_gen_mode | 0x1)
        while (mmio.read(REG_STATUS) & 0x2) == 0:
            pass
        mmio.read(REG_STATUS)  # clear

    rtl_times = []
    thermal_log = []
    temp_sample_every = max(1, args.iters // 20)

    for i in range(args.iters):
        t0 = time.perf_counter_ns()
        mmio.write(REG_CTRL, sig_gen_mode | 0x1)
        # Wait for busy clear + last_done set
        while (mmio.read(REG_STATUS) & 0x2) == 0:
            pass
        t1 = time.perf_counter_ns()
        rtl_times.append((t1 - t0) / 1000.0)  # us

        if i % temp_sample_every == 0:
            try:
                with open("/sys/class/thermal/thermal_zone0/temp") as f:
                    thermal_log.append(int(f.read().strip()) / 1000.0)
            except FileNotFoundError:
                pass

    # -------------------------------------------------------------------------
    # NumPy FFT benchmark
    # -------------------------------------------------------------------------
    print(f"[*] Running {args.iters} NumPy FFTs (ARM Cortex-A9)...")

    rng = np.random.default_rng(seed=0)
    samples = rng.integers(-5000, 5000, size=N_FFT).astype(np.int16)
    samples_f32 = samples.astype(np.float32) / 32768.0

    # Warmup
    for _ in range(10):
        _ = np.fft.fft(samples_f32)

    numpy_times = []
    for _ in range(args.iters):
        t0 = time.perf_counter_ns()
        _ = np.fft.fft(samples_f32)
        t1 = time.perf_counter_ns()
        numpy_times.append((t1 - t0) / 1000.0)

    # -------------------------------------------------------------------------
    # Report
    # -------------------------------------------------------------------------
    rtl_mean = statistics.mean(rtl_times)
    rtl_std = statistics.stdev(rtl_times) if len(rtl_times) > 1 else 0.0
    np_mean = statistics.mean(numpy_times)
    np_std = statistics.stdev(numpy_times) if len(numpy_times) > 1 else 0.0

    speedup = np_mean / rtl_mean

    results = {
        "iters": args.iters,
        "rtl_mean_us": rtl_mean,
        "rtl_std_us": rtl_std,
        "rtl_min_us": min(rtl_times),
        "rtl_max_us": max(rtl_times),
        "numpy_mean_us": np_mean,
        "numpy_std_us": np_std,
        "numpy_min_us": min(numpy_times),
        "numpy_max_us": max(numpy_times),
        "speedup_rtl_over_numpy": speedup,
        "rtl_clock_mhz": 100,
        "n_fft": N_FFT,
        "thermal_log_celsius": thermal_log,
    }

    out_path = Path(args.output)
    out_path.write_text(json.dumps(results, indent=2))

    print()
    print("=" * 60)
    print(f"  RTL FFT    : {rtl_mean:7.2f} ± {rtl_std:5.2f} us")
    print(f"  NumPy FFT  : {np_mean:7.2f} ± {np_std:5.2f} us")
    print(f"  Speedup    : {speedup:5.2f}x")
    if thermal_log:
        print(f"  Thermal    : {min(thermal_log):.1f}°C → {max(thermal_log):.1f}°C")
    print("=" * 60)
    print(f"[✓] Results saved to: {out_path.resolve()}")


if __name__ == "__main__":
    main()
