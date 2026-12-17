"""Cocotb testbench for hanning_window.vhd.

Bit-exact validation against the Python golden model applying:
  y[n] = (x[n] * HANNING_COEFS[n]) >> 15

Tests:
  1. Initial reset state
  2. Impulse: delta input -> output = coef[0]
  3. Full 256-sample sequence: output bit-exact vs NumPy Q1.15
  4. Index wraparound after N samples
"""
import os
import sys
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge
import numpy as np

# Load golden coefficients from the generated file
GOLDEN_DIR = Path(__file__).resolve().parent.parent / "golden"
COEFFS_Q15 = np.load(GOLDEN_DIR / "hanning_coeffs_q15.npy").astype(np.int32)  # int32 for mults
N_FFT = 256


def apply_hanning_golden(x: np.ndarray) -> np.ndarray:
    """Golden model: multiply x[n] * coef[n], truncate to Q1.15.

    Replicates the RTL's >> 15 shift exactly.
    """
    # int32 multiplication to avoid overflow
    product = x.astype(np.int32) * COEFFS_Q15
    # Truncate to Q1.15: bits [30:15]. Signed arithmetic right shift.
    # In Python, >> on int32 is an arithmetic shift (preserves sign).
    return (product >> 15).astype(np.int16)


async def reset_dut(dut):
    """Synchronous reset."""
    dut.rstn.value = 0
    dut.valid_in.value = 0
    dut.data_in.value = 0
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)
    dut.rstn.value = 1
    await RisingEdge(dut.clk)


@cocotb.test()
async def test_reset_state(dut):
    """After reset, valid_out must be 0 and bin_idx = 0."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    assert dut.valid_out.value == 0, f"valid_out after reset: {dut.valid_out.value}, expected 0"
    assert int(dut.bin_idx_o.value) == 0, f"bin_idx: {int(dut.bin_idx_o.value)}, expected 0"


@cocotb.test()
async def test_impulse(dut):
    """Input = 0x7FFF (almost +1.0) at bin 0, rest zero -> output[0] ~ coef[0].

    Since Hanning coef[0] is 0.0, output must be 0.
    At bin 1 we would expect coef[1] ~ 0.0001...
    """
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    # Send 1 sample = 32767 (almost +1 in Q1.15)
    dut.valid_in.value = 1
    dut.data_in.value = 32767
    await RisingEdge(dut.clk)
    dut.valid_in.value = 0
    dut.data_in.value = 0

    # Wait 2 cycles of latency (stage 1 + stage 2)
    await RisingEdge(dut.clk)
    await RisingEdge(dut.clk)

    # Model: output = (32767 * COEFFS[0]) >> 15 = (32767 * 0) >> 15 = 0
    expected = apply_hanning_golden(np.array([32767]))[0]
    actual = int(dut.data_out.value.signed_integer)
    assert actual == expected, f"Impulse bin 0: actual={actual}, expected={expected}"


@cocotb.test()
async def test_full_sequence_vs_golden(dut):
    """Send 256 random samples, validate each output bit-exact vs golden."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    # Generate reproducible random vector
    rng = np.random.default_rng(seed=42)
    samples = rng.integers(-32768, 32768, size=N_FFT, dtype=np.int16)
    expected = apply_hanning_golden(samples)

    # Send all samples, collect outputs
    outputs = []
    dut.valid_in.value = 1
    for i in range(N_FFT + 2):  # +2 for pipeline latency
        if i < N_FFT:
            dut.data_in.value = int(samples[i])
        else:
            dut.data_in.value = 0
            dut.valid_in.value = 0
        await RisingEdge(dut.clk)
        if int(dut.valid_out.value) == 1:
            outputs.append(int(dut.data_out.value.signed_integer))

    assert len(outputs) == N_FFT, f"Expected {N_FFT} outputs, got {len(outputs)}"

    mismatches = []
    for i in range(N_FFT):
        if outputs[i] != expected[i]:
            mismatches.append((i, outputs[i], int(expected[i]), int(samples[i]), int(COEFFS_Q15[i])))

    if mismatches:
        msg = f"Bit-exact failure on {len(mismatches)}/{N_FFT} samples.\nFirst 5:\n"
        for i, got, exp, x, c in mismatches[:5]:
            msg += f"  bin[{i}]: got={got}, exp={exp}, x={x}, coef={c}\n"
        raise AssertionError(msg)


@cocotb.test()
async def test_index_wraparound(dut):
    """After N_FFT samples, bin_idx must wrap to 0."""
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    await reset_dut(dut)

    dut.valid_in.value = 1
    dut.data_in.value = 100
    for _ in range(N_FFT):
        await RisingEdge(dut.clk)

    # ReadOnly: let the synchronous processes propagate their assignments
    # before reading. Without this, dut.bin_idx_o still reflects the pre-edge value.
    await ReadOnly()
    assert int(dut.bin_idx_o.value) == 0, (
        f"Wraparound: bin_idx={int(dut.bin_idx_o.value)}, expected 0"
    )
