"""Cocotb testbench for signal_generator.vhd (DDS).

Validates:
  1. Reset state
  2. Enable off -> valid_out = 0
  3. Frequency sweep: different phase_inc values yield different periods
  4. Golden model: sine amplitude ~ 32767, period = 2^32 / phase_inc cycles
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
import numpy as np


async def reset_dut(dut):
    dut.rstn.value = 0
    dut.enable.value = 0
    dut.phase_inc.value = 0
    for _ in range(3):
        await RisingEdge(dut.clk)
    dut.rstn.value = 1
    await RisingEdge(dut.clk)


@cocotb.test()
async def test_reset_state(dut):
    """After reset: valid_out = 0, data_out = 0."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    assert int(dut.valid_out.value) == 0
    assert int(dut.data_out.value.signed_integer) == 0


@cocotb.test()
async def test_enable_off(dut):
    """With enable=0, valid_out stays at 0."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)
    dut.phase_inc.value = 1000000
    dut.enable.value = 0
    for _ in range(10):
        await RisingEdge(dut.clk)
        assert int(dut.valid_out.value) == 0


@cocotb.test()
async def test_sine_waveform(dut):
    """With a specific phase_inc, capture N samples and verify sine shape.

    For phase_inc = 2^32 / 256 = 16777216 the period is 256 cycles -> 1 full sine cycle.
    """
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    phase_inc = 2**32 // 256  # period = 256 cycles
    dut.phase_inc.value = phase_inc
    dut.enable.value = 1

    # Wait 1 setup cycle + capture 256 samples
    await RisingEdge(dut.clk)
    samples = []
    for _ in range(256):
        await RisingEdge(dut.clk)
        samples.append(int(dut.data_out.value.signed_integer))

    samples = np.array(samples)

    # Check 1: reasonable peak amplitude (not exactly 32767 due to quantization)
    assert samples.max() > 30000, f"Max amplitude too low: {samples.max()}"
    assert samples.min() < -30000, f"Min amplitude too high: {samples.min()}"

    # Check 2: FFT of the samples must peak at bin 1 (1 cycle in 256 samples)
    fft_mag = np.abs(np.fft.fft(samples.astype(np.float32)))
    peak_bin = np.argmax(fft_mag[:128])
    assert peak_bin == 1, f"FFT peak at bin {peak_bin}, expected bin 1"


@cocotb.test()
async def test_different_frequencies(dut):
    """Try 3 different frequencies and verify the FFT peak lands where expected."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())

    for target_bin in [2, 5, 10]:
        await reset_dut(dut)
        phase_inc = (2**32 * target_bin) // 256
        dut.phase_inc.value = phase_inc
        dut.enable.value = 1

        await RisingEdge(dut.clk)
        samples = []
        for _ in range(256):
            await RisingEdge(dut.clk)
            samples.append(int(dut.data_out.value.signed_integer))

        samples = np.array(samples, dtype=np.float32)
        fft_mag = np.abs(np.fft.fft(samples))
        peak_bin = int(np.argmax(fft_mag[:128]))

        assert peak_bin == target_bin, (
            f"For phase_inc={phase_inc}, peak expected at bin {target_bin}, got {peak_bin}"
        )
