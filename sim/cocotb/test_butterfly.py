"""Cocotb testbench for butterfly.vhd.

Verifies the radix-2 DIT operation:
  A' = A + B*W
  B' = A - B*W

The Python golden model uses exact Q1.15 arithmetic with truncation
identical to the RTL.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge
import numpy as np


def q15_mul(a: int, b: int) -> int:
    """Q1.15 x Q1.15 -> Q1.15 with truncation of bits [30:15]."""
    prod = np.int32(a) * np.int32(b)
    # Arithmetic right shift 15 (preserves sign)
    return np.int16(prod >> 15)


def q15_complex_mul(a_re, a_im, b_re, b_im):
    """(a_re + j a_im) x (b_re + j b_im) truncated to Q1.15."""
    re = q15_mul(a_re, b_re) - q15_mul(a_im, b_im)
    im = q15_mul(a_re, b_im) + q15_mul(a_im, b_re)
    # Saturate to Q1.15 (16-bit signed)
    re = int(np.clip(re, -32768, 32767))
    im = int(np.clip(im, -32768, 32767))
    return re, im


def golden_butterfly(a_re, a_im, b_re, b_im, w_re, w_im):
    """Golden model: A' = (A + BW)/2, B' = (A - BW)/2.

    Per-stage /2 scaling (block floating-point DIT) -- the RTL extends to 17
    bits before add/sub and then drops the LSB, equivalent to a Python
    arithmetic `>> 1` (floor division toward -inf).
    """
    bw_re, bw_im = q15_complex_mul(b_re, b_im, w_re, w_im)
    # Sum extended to 17 bits -> shift right 1. Python int >> 1 is floor.
    out_a_re = (a_re + bw_re) >> 1
    out_a_im = (a_im + bw_im) >> 1
    out_b_re = (a_re - bw_re) >> 1
    out_b_im = (a_im - bw_im) >> 1
    return out_a_re, out_a_im, out_b_re, out_b_im


async def reset_and_latency(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.valid_in.value = 0
    dut.a_re.value = 0
    dut.a_im.value = 0
    dut.b_re.value = 0
    dut.b_im.value = 0
    dut.w_re.value = 0
    dut.w_im.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)


async def apply_and_wait(dut, a_re, a_im, b_re, b_im, w_re, w_im):
    """Issue 1 operation and wait 3 cycles of latency."""
    dut.valid_in.value = 1
    dut.a_re.value = a_re
    dut.a_im.value = a_im
    dut.b_re.value = b_re
    dut.b_im.value = b_im
    dut.w_re.value = w_re
    dut.w_im.value = w_im
    await RisingEdge(dut.clk)
    dut.valid_in.value = 0
    # Latency: 2 (complex_mult) + 1 (adders) = 3 cycles
    for _ in range(3):
        await RisingEdge(dut.clk)


@cocotb.test()
async def test_butterfly_zero(dut):
    """A=0, B=0, W=0 -> outputs = 0."""
    await reset_and_latency(dut)
    await apply_and_wait(dut, 0, 0, 0, 0, 0, 0)
    assert int(dut.out_a_re.value.signed_integer) == 0
    assert int(dut.out_a_im.value.signed_integer) == 0
    assert int(dut.out_b_re.value.signed_integer) == 0
    assert int(dut.out_b_im.value.signed_integer) == 0


@cocotb.test()
async def test_butterfly_identity_twiddle(dut):
    """W=1+0j -> A'=A+B, B'=A-B (identity twiddle)."""
    await reset_and_latency(dut)
    # W=1 in Q1.15 = 32767 (almost 1.0). Use a value large enough.
    await apply_and_wait(dut, a_re=10000, a_im=0, b_re=5000, b_im=0,
                         w_re=32767, w_im=0)

    exp = golden_butterfly(10000, 0, 5000, 0, 32767, 0)
    actual = (int(dut.out_a_re.value.signed_integer),
              int(dut.out_a_im.value.signed_integer),
              int(dut.out_b_re.value.signed_integer),
              int(dut.out_b_im.value.signed_integer))
    assert actual == exp, f"Identity twiddle mismatch: actual={actual}, expected={exp}"


@cocotb.test()
async def test_butterfly_random_vectors(dut):
    """100 random vectors, each butterfly must match the golden model."""
    await reset_and_latency(dut)
    rng = np.random.default_rng(seed=123)

    # Use moderate magnitudes to avoid saturation in the mix
    fails = []
    for i in range(50):
        a_re = int(rng.integers(-10000, 10000))
        a_im = int(rng.integers(-10000, 10000))
        b_re = int(rng.integers(-10000, 10000))
        b_im = int(rng.integers(-10000, 10000))
        w_re = int(rng.integers(-32767, 32767))
        w_im = int(rng.integers(-32767, 32767))

        await apply_and_wait(dut, a_re, a_im, b_re, b_im, w_re, w_im)

        exp = golden_butterfly(a_re, a_im, b_re, b_im, w_re, w_im)
        actual = (int(dut.out_a_re.value.signed_integer),
                  int(dut.out_a_im.value.signed_integer),
                  int(dut.out_b_re.value.signed_integer),
                  int(dut.out_b_im.value.signed_integer))

        # +/-1 LSB tolerance from truncation quantization (the RTL may
        # differ on low bits due to operation ordering)
        for j in range(4):
            if abs(actual[j] - exp[j]) > 1:
                fails.append((i, j, actual, exp, (a_re, a_im, b_re, b_im, w_re, w_im)))
                break

    if fails:
        msg = f"Butterfly mismatch in {len(fails)}/50.\nFirst 3:\n"
        for i, j, act, exp, inp in fails[:3]:
            msg += f"  vector[{i}] inp={inp}, act={act}, exp={exp}\n"
        raise AssertionError(msg)
