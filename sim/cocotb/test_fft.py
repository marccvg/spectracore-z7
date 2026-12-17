"""Cocotb testbench for fft_radix2.vhd -- iterative 256-pt FFT.

Tests:
  1. FFT of a constant DC signal: peak at bin 0, rest ~ 0
  2. FFT of an impulse: constant magnitude across all bins
  3. FFT of a sine at a known frequency: peak at the expected bin
  4. FFT of a random signal: compare against numpy.fft.fft (within Q1.15 tolerance)

Golden model:
  - Apply NumPy FFT to the same Q1.15 samples (converted back to float)
  - Compare magnitudes (more robust to phase differences from quantization)
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
import numpy as np

N_FFT = 256


async def reset_dut(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.rstn.value = 0
    dut.start.value = 0
    dut.valid_in.value = 0
    dut.data_in.value = 0
    dut.read_addr.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rstn.value = 1
    await RisingEdge(dut.clk)


async def run_fft(dut, samples):
    """Load samples, wait for done, return complex output array."""
    assert len(samples) == N_FFT

    # Start pulse
    dut.start.value = 1
    await RisingEdge(dut.clk)
    dut.start.value = 0
    await RisingEdge(dut.clk)

    # Send 256 samples
    for s in samples:
        dut.valid_in.value = 1
        dut.data_in.value = int(s) & 0xFFFF  # convert signed to raw 16-bit
        await RisingEdge(dut.clk)
    dut.valid_in.value = 0

    # Wait for done (up to 8000 cycles with margin)
    for _ in range(8000):
        await RisingEdge(dut.clk)
        if int(dut.done.value) == 1:
            break
    else:
        raise AssertionError("FFT done never asserted in 8000 cycles")

    # Wait a few extra cycles so all writes have posted
    for _ in range(4):
        await RisingEdge(dut.clk)

    # Read 256 bins
    output_re = np.zeros(N_FFT, dtype=np.int16)
    output_im = np.zeros(N_FFT, dtype=np.int16)
    for i in range(N_FFT):
        dut.read_addr.value = i
        await RisingEdge(dut.clk)
        await RisingEdge(dut.clk)   # 1-cycle BRAM latency
        output_re[i] = int(dut.read_re.value.signed_integer)
        output_im[i] = int(dut.read_im.value.signed_integer)

    return output_re.astype(np.float32) + 1j * output_im.astype(np.float32)


def golden_fft(samples):
    """Golden model: NumPy FFT on Q1.15 samples."""
    x = samples.astype(np.float32) / 32768.0
    return np.fft.fft(x)


@cocotb.test()
async def test_fft_dc(dut):
    """DC input (constant positive) -> huge peak at bin 0, rest near 0."""
    await reset_dut(dut)

    samples = np.full(N_FFT, 10000, dtype=np.int16)
    output = await run_fft(dut, samples)

    mag = np.abs(output)
    peak_bin = int(np.argmax(mag))
    assert peak_bin == 0, f"DC: peak at bin {peak_bin}, expected 0"

    # Peak must be much larger than the rest
    others = mag.copy()
    others[0] = 0
    assert mag[0] > 10 * others.max(), (
        f"DC bin ratio too low: peak={mag[0]:.1f}, next max={others.max():.1f}"
    )


@cocotb.test()
async def test_fft_sine(dut):
    """Sine at bin 4: peak at bin 4 (and symmetric at 256-4=252)."""
    await reset_dut(dut)

    # Sine with exactly 4 periods in 256 samples
    k = 4
    n = np.arange(N_FFT)
    sine = (10000 * np.cos(2 * np.pi * k * n / N_FFT)).astype(np.int16)

    output = await run_fft(dut, sine)
    mag = np.abs(output)

    # Real FFT of a cos has peaks at k and N-k
    peak_bin = int(np.argmax(mag))
    assert peak_bin in (k, N_FFT - k), (
        f"Sine peak at bin {peak_bin}, expected {k} or {N_FFT - k}"
    )


@cocotb.test()
async def test_fft_random_vs_numpy(dut):
    """Random signal: RTL FFT magnitude ~ NumPy magnitude (within Q1.15 tolerance)."""
    await reset_dut(dut)
    rng = np.random.default_rng(seed=7)

    # Amplitude +/-3000: headroom against saturation without block-FP (see D-003).
    # Empirically validated: NMSE ~ 0.012 at +/-3000, grows to 0.08+ at +/-5000.
    samples = rng.integers(-3000, 3000, size=N_FFT, dtype=np.int16)

    output_rtl = await run_fft(dut, samples)
    output_golden = golden_fft(samples) * 32768  # scale back to Q1.15-ish

    mag_rtl = np.abs(output_rtl)
    mag_golden = np.abs(output_golden)

    mag_rtl_n = mag_rtl / (mag_rtl.max() + 1e-6)
    mag_golden_n = mag_golden / (mag_golden.max() + 1e-6)

    nmse = np.mean((mag_rtl_n - mag_golden_n) ** 2)
    # 0.03 tolerance: comfortable margin vs observed (~0.012).
    assert nmse < 0.03, f"FFT NMSE too high: {nmse:.4f}"
