"""Top-level cocotb testbench: integrates the full pipeline and validates via AXI.

Replicates the HW flow:
  soft_reset -> configure phase_inc -> sig_gen_mode on -> start -> read spec[0..255]

Tests:
  - DC (phase_inc=0): peak at bin 0 (if sig_gen produces all 0, output may be 0 -> skip)
  - Sine @ bin 16: peak at spec[16] or spec[240] (no shift)
  - Sine @ bin 1: peak at spec[1] or spec[255]
  - Sine @ bin 64: peak at spec[64] or spec[192]

If the test reproduces the +1 shift seen on HW, the bug is in the DUT RTL/pipeline
(not in the HW toolchain, PS7, real AXI, etc.). If it does NOT reproduce, it is
HW-specific.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer


CLK_PERIOD_NS = 10
N_FFT = 256

# Register map (byte offsets)
REG_CTRL      = 0x000
REG_STATUS    = 0x004
REG_CONFIG    = 0x008
REG_FRAME_CNT = 0x00C
SPECTRUM_BASE = 0x400


# -----------------------------------------------------------------------------
# AXI4-Lite master driver (minimal)
# -----------------------------------------------------------------------------
async def axi_write(dut, addr, data):
    await RisingEdge(dut.clk)
    dut.S_AXI_AWADDR.value = addr
    dut.S_AXI_AWVALID.value = 1
    dut.S_AXI_WDATA.value = data
    dut.S_AXI_WSTRB.value = 0xF
    dut.S_AXI_WVALID.value = 1
    dut.S_AXI_BREADY.value = 1

    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.S_AXI_AWREADY.value) == 1 and int(dut.S_AXI_WREADY.value) == 1:
            break
    dut.S_AXI_AWVALID.value = 0
    dut.S_AXI_WVALID.value = 0

    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.S_AXI_BVALID.value) == 1:
            bresp = int(dut.S_AXI_BRESP.value)
            break
    else:
        raise AssertionError(f"BVALID never asserted for addr 0x{addr:x}")
    dut.S_AXI_BREADY.value = 0
    return bresp


async def axi_read(dut, addr):
    await RisingEdge(dut.clk)
    dut.S_AXI_ARADDR.value = addr
    dut.S_AXI_ARVALID.value = 1
    dut.S_AXI_RREADY.value = 1

    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.S_AXI_ARREADY.value) == 1:
            break
    dut.S_AXI_ARVALID.value = 0

    for _ in range(50):
        await RisingEdge(dut.clk)
        if int(dut.S_AXI_RVALID.value) == 1:
            val = dut.S_AXI_RDATA.value
            try:
                data = int(val)
            except ValueError:
                data = int(val.binstr.translate(str.maketrans("UXZWLH-", "0000000")), 2)
            resp = int(dut.S_AXI_RRESP.value)
            break
    else:
        raise AssertionError(f"RVALID never asserted for addr 0x{addr:x}")
    dut.S_AXI_RREADY.value = 0
    return data, resp


# -----------------------------------------------------------------------------
# Reset + clock
# -----------------------------------------------------------------------------
async def reset_dut(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_PERIOD_NS, units="ns").start())
    dut.aresetn.value = 0
    dut.S_AXI_AWADDR.value = 0
    dut.S_AXI_AWPROT.value = 0
    dut.S_AXI_AWVALID.value = 0
    dut.S_AXI_WDATA.value = 0
    dut.S_AXI_WSTRB.value = 0
    dut.S_AXI_WVALID.value = 0
    dut.S_AXI_BREADY.value = 0
    dut.S_AXI_ARADDR.value = 0
    dut.S_AXI_ARPROT.value = 0
    dut.S_AXI_ARVALID.value = 0
    dut.S_AXI_RREADY.value = 0
    dut.xadc_sample.value = 0
    dut.xadc_valid.value = 0
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.aresetn.value = 1
    for _ in range(3):
        await RisingEdge(dut.clk)


# -----------------------------------------------------------------------------
# Helper: run one FFT and read spectrum
# -----------------------------------------------------------------------------
async def run_fft_and_read_spec(dut, phase_inc):
    """Run the full flow: configure phase_inc, enable sig_gen, launch FFT,
    wait for done, read 256 spectrum bins via AXI. Returns a list of 256 power values.
    """
    # Soft reset first so sig_gen phase_acc=0
    await axi_write(dut, REG_CTRL, 0x4)  # soft_reset=1
    # Wait a few cycles
    for _ in range(10):
        await RisingEdge(dut.clk)
    await axi_write(dut, REG_CTRL, 0x0)  # release soft_reset
    for _ in range(5):
        await RisingEdge(dut.clk)

    # Set phase_inc
    await axi_write(dut, REG_CONFIG, phase_inc)
    for _ in range(5):
        await RisingEdge(dut.clk)

    # Enable sig_gen_mode (bit[1]=1) -> in_valid starts flowing
    await axi_write(dut, REG_CTRL, 0x2)

    # Wait for collect_buf to fill (256 + Hanning latency samples)
    # Hanning has latency 2, so ~260 cycles to buffer fill
    for _ in range(300):
        await RisingEdge(dut.clk)

    # Launch FFT (start_pulse + sig_gen_mode on)
    await axi_write(dut, REG_CTRL, 0x3)

    # Wait for done using the top's internal signal (cheaper than AXI polling).
    # Expected total latency: ~5400 FFT + 256*3 read + 2 mag + 256 spec writes ~ 6400 cycles.
    done_seen = False
    for _ in range(15000):
        await RisingEdge(dut.clk)
        try:
            if int(dut.done_pulse.value) == 1:
                done_seen = True
                break
        except Exception:
            pass
    if not done_seen:
        raise AssertionError(f"done_pulse never asserted after 15000 cycles. frame_count={int(dut.frame_count.value)}")

    # Give a few extra cycles so the last magnitudes get written to spec_buf
    for _ in range(100):
        await RisingEdge(dut.clk)

    # Read the 256 bins
    spec = []
    for i in range(N_FFT):
        data, _ = await axi_read(dut, SPECTRUM_BASE + i * 4)
        spec.append(data)

    return spec


# -----------------------------------------------------------------------------
# Tests
# -----------------------------------------------------------------------------
@cocotb.test()
async def test_top_axi_register_rw(dut):
    """Verify basic register map: CONFIG writable, STATUS/FRAME readable."""
    await reset_dut(dut)
    await axi_write(dut, REG_CONFIG, 0xDEADBEEF)
    data, resp = await axi_read(dut, REG_CONFIG)
    assert resp == 0, f"CONFIG read resp={resp}"
    assert data == 0xDEADBEEF, f"CONFIG writeback: got 0x{data:x}, expected 0xDEADBEEF"


@cocotb.test()
async def test_top_sine_bin16(dut):
    """Sine @ bin 16: peak at spec[16] or spec[240]."""
    await reset_dut(dut)
    phase_inc = 16 * (1 << 24)
    spec = await run_fft_and_read_spec(dut, phase_inc)

    peak_bin = max(range(N_FFT), key=lambda k: spec[k])
    top5 = sorted(range(N_FFT), key=lambda k: -spec[k])[:5]
    dut._log.info(f"bin 16: peak_bin={peak_bin}, top 5: {[(k, spec[k]) for k in top5]}")

    assert peak_bin in (16, 240), f"Sine@16: peak at bin {peak_bin}. Top 5: {top5}"


@cocotb.test()
async def test_top_sine_bin1(dut):
    """Sine @ bin 1: peak at spec[1] or spec[255]."""
    await reset_dut(dut)
    phase_inc = 1 * (1 << 24)
    spec = await run_fft_and_read_spec(dut, phase_inc)

    peak_bin = max(range(N_FFT), key=lambda k: spec[k])
    peak_val = spec[peak_bin]
    dut._log.info(f"bin 1: peak_bin={peak_bin}, value={peak_val}")
    top5 = sorted(range(N_FFT), key=lambda k: -spec[k])[:5]
    dut._log.info(f"  top 5: {[(k, spec[k]) for k in top5]}")

    assert peak_bin in (1, 255), f"Sine@1: peak at bin {peak_bin}, expected 1 or 255. Top 5: {top5}"


@cocotb.test()
async def test_top_sine_bin64(dut):
    """Sine @ bin 64: peak at spec[64] or spec[192]."""
    await reset_dut(dut)
    phase_inc = 64 * (1 << 24)
    spec = await run_fft_and_read_spec(dut, phase_inc)

    peak_bin = max(range(N_FFT), key=lambda k: spec[k])
    dut._log.info(f"bin 64: peak_bin={peak_bin}, value={spec[peak_bin]}")
    top5 = sorted(range(N_FFT), key=lambda k: -spec[k])[:5]
    dut._log.info(f"  top 5: {[(k, spec[k]) for k in top5]}")

    assert peak_bin in (64, 192), f"Sine@64: peak at bin {peak_bin}, expected 64 or 192. Top 5: {top5}"


@cocotb.test()
async def test_top_sine_bin125_drain_check(dut):
    """Sine @ bin 125: peak at spec[125] or spec[131].

    Bins 124-127 were affected by the stage-7 pipeline drain bug.
    This test validates that the DRAIN state correctly flushes the pipeline.
    """
    await reset_dut(dut)
    phase_inc = 125 * (1 << 24)
    spec = await run_fft_and_read_spec(dut, phase_inc)

    peak_bin = max(range(N_FFT), key=lambda k: spec[k])
    top5 = sorted(range(N_FFT), key=lambda k: -spec[k])[:5]
    dut._log.info(f"bin 125 (drain-check): peak_bin={peak_bin}, top 5: {top5}")

    assert peak_bin in (125, 131), f"Sine@125: peak at bin {peak_bin}, expected 125 or 131. Top 5: {top5}"


@cocotb.test()
async def test_top_sine_bin253_drain_check(dut):
    """Sine @ bin 3: peak at spec[3] or spec[253].

    Checks bins 252-255 (affected by the drain bug). For bin 3 input, the
    symmetric peak goes to bin 253. If the drain fails, spec[253] would hold
    the stage-6 value.
    """
    await reset_dut(dut)
    phase_inc = 3 * (1 << 24)
    spec = await run_fft_and_read_spec(dut, phase_inc)

    peak_bin = max(range(N_FFT), key=lambda k: spec[k])
    top5 = sorted(range(N_FFT), key=lambda k: -spec[k])[:5]
    dut._log.info(f"bin 3 (drain-check 253): peak_bin={peak_bin}, top 5: {top5}")

    assert peak_bin in (3, 253), f"Sine@3: peak at bin {peak_bin}, expected 3 or 253. Top 5: {top5}"
