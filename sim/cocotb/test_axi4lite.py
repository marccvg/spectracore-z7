"""Cocotb testbench for axi4lite_ctrl.vhd.

Minimal AXI4-Lite driver (no cocotbext-axi) + register-map tests.

Tests:
  - Write/read of CTRL
  - Write/read of CONFIG (phase_inc)
  - Read of STATUS reflects busy and i_done_pulse
  - CTRL bit[0] generates 1 start_pulse
  - Read at an invalid address returns SLVERR
  - Spectrum range [0x400-0x7FC] returns data from the DUT's i_spec_rd_data
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge, Timer


# ------------------------------------------------------------------
# AXI4-Lite driver (minimal, no backpressure)
# ------------------------------------------------------------------

async def axi_write(dut, addr, data):
    """Write 1 word to the slave."""
    await RisingEdge(dut.S_AXI_ACLK)
    dut.S_AXI_AWADDR.value = addr
    dut.S_AXI_AWVALID.value = 1
    dut.S_AXI_WDATA.value = data
    dut.S_AXI_WSTRB.value = 0xF
    dut.S_AXI_WVALID.value = 1
    dut.S_AXI_BREADY.value = 1

    # Wait for aw/w handshakes
    for _ in range(20):
        await RisingEdge(dut.S_AXI_ACLK)
        if int(dut.S_AXI_AWREADY.value) == 1 and int(dut.S_AXI_WREADY.value) == 1:
            break

    dut.S_AXI_AWVALID.value = 0
    dut.S_AXI_WVALID.value = 0

    # Wait for bvalid
    for _ in range(20):
        await RisingEdge(dut.S_AXI_ACLK)
        if int(dut.S_AXI_BVALID.value) == 1:
            bresp = int(dut.S_AXI_BRESP.value)
            break
    else:
        raise AssertionError("BVALID never asserted")

    dut.S_AXI_BREADY.value = 0
    return bresp


async def axi_read(dut, addr):
    """Read 1 word."""
    await RisingEdge(dut.S_AXI_ACLK)
    dut.S_AXI_ARADDR.value = addr
    dut.S_AXI_ARVALID.value = 1
    dut.S_AXI_RREADY.value = 1

    for _ in range(20):
        await RisingEdge(dut.S_AXI_ACLK)
        if int(dut.S_AXI_ARREADY.value) == 1:
            break
    dut.S_AXI_ARVALID.value = 0

    for _ in range(20):
        await RisingEdge(dut.S_AXI_ACLK)
        if int(dut.S_AXI_RVALID.value) == 1:
            data = int(dut.S_AXI_RDATA.value)
            resp = int(dut.S_AXI_RRESP.value)
            break
    else:
        raise AssertionError("RVALID never asserted")

    dut.S_AXI_RREADY.value = 0
    return data, resp


# ------------------------------------------------------------------
# Tests
# ------------------------------------------------------------------

async def reset(dut):
    cocotb.start_soon(Clock(dut.S_AXI_ACLK, 10, units="ns").start())
    dut.S_AXI_ARESETN.value = 0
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
    dut.i_busy.value = 0
    dut.i_done_pulse.value = 0
    dut.i_frame_count.value = 0
    dut.i_spec_rd_data.value = 0
    for _ in range(5):
        await RisingEdge(dut.S_AXI_ACLK)
    dut.S_AXI_ARESETN.value = 1
    for _ in range(3):
        await RisingEdge(dut.S_AXI_ACLK)


@cocotb.test()
async def test_write_read_config(dut):
    """CONFIG @0x008 = phase_inc. Write then read back."""
    await reset(dut)
    test_val = 0xDEADBEEF
    resp = await axi_write(dut, 0x008, test_val)
    assert resp == 0, f"CONFIG write BRESP={resp}"

    data, resp = await axi_read(dut, 0x008)
    assert resp == 0
    assert data == test_val, f"CONFIG read {data:#x} != {test_val:#x}"
    assert int(dut.o_phase_inc.value) == test_val


@cocotb.test()
async def test_ctrl_start_pulse(dut):
    """Writing bit[0]=1 to CTRL triggers 1 pulse on o_start_pulse."""
    await reset(dut)

    # Monitor start_pulse
    start_pulses = []

    async def monitor():
        while True:
            await RisingEdge(dut.S_AXI_ACLK)
            if int(dut.o_start_pulse.value) == 1:
                start_pulses.append(1)

    cocotb.start_soon(monitor())

    await axi_write(dut, 0x000, 0x1)
    # Wait a few cycles to observe the pulse
    for _ in range(10):
        await RisingEdge(dut.S_AXI_ACLK)

    assert len(start_pulses) == 1, f"Expected 1 start_pulse, got {len(start_pulses)}"


@cocotb.test()
async def test_status_reflects_busy(dut):
    """If i_busy=1, STATUS bit[0]=1."""
    await reset(dut)
    dut.i_busy.value = 1
    for _ in range(3):
        await RisingEdge(dut.S_AXI_ACLK)
    data, _ = await axi_read(dut, 0x004)
    assert (data & 0x1) == 1, f"STATUS bit[0]={data & 0x1}, expected 1"

    dut.i_busy.value = 0
    for _ in range(3):
        await RisingEdge(dut.S_AXI_ACLK)
    data, _ = await axi_read(dut, 0x004)
    assert (data & 0x1) == 0


@cocotb.test()
async def test_frame_counter_read(dut):
    """FRAME_CNT @0x00C returns i_frame_count."""
    await reset(dut)
    dut.i_frame_count.value = 42
    for _ in range(3):
        await RisingEdge(dut.S_AXI_ACLK)
    data, _ = await axi_read(dut, 0x00C)
    assert data == 42, f"FRAME_CNT={data}, expected 42"


@cocotb.test()
async def test_spectrum_read(dut):
    """Reads of 0x400 (bin 0) and 0x404 (bin 1) return spec_rd_data."""
    await reset(dut)

    # Initialize spec_rd_data to 0 so the bus does not start as 'U'
    dut.i_spec_rd_data.value = 0

    # Model: the DUT drives spec_rd_addr; we respond via a function.
    # Sample on FallingEdge: mid-cycle, all DUT assignments from the previous
    # rising edge have already propagated through deltas. Writing
    # i_spec_rd_data on FallingEdge also gives half a cycle so that the
    # DUT's next rising edge reads it stable.
    async def spec_responder():
        while True:
            await FallingEdge(dut.S_AXI_ACLK)
            val = dut.o_spec_rd_addr.value
            # Resolve 'U'/'X' to 0 so we do not break during the first cycles.
            addr = int(val.binstr.translate(str.maketrans("UXZWLH-", "0000000")), 2)
            dut.i_spec_rd_data.value = addr * 100  # recognisable pattern

    cocotb.start_soon(spec_responder())

    # bin 0
    data, resp = await axi_read(dut, 0x400)
    assert resp == 0, f"spectrum read bresp={resp}"
    # bin 1 -- after several cycles the responder has latched the new addr
    data1, _ = await axi_read(dut, 0x404)

    # Check that they differ (different pattern per addr)
    assert data != data1, f"spectrum reads returned same: {data:#x} vs {data1:#x}"


@cocotb.test()
async def test_invalid_write_slverr(dut):
    """Write to a non-writable address (e.g. STATUS @0x004) returns SLVERR."""
    await reset(dut)
    resp = await axi_write(dut, 0x004, 0x1234)
    assert resp == 2, f"Expected SLVERR (2), got {resp}"
