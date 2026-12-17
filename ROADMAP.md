# Roadmap — SpectraCore-Z7

Phase 1 of the **SpectraSwarm-Z7** portfolio chain. Status per milestone below.

## SpectraCore-Z7 milestones

| # | Milestone | Acceptance criterion | Status |
|---|---|---|---|
| 1 | Hanning window + coefficient package | Cocotb testbench passes against Python golden | done |
| 2 | Signal generator (DDS) + twiddle ROM | NumPy golden bit-exact match | done |
| 3 | Butterfly unit + complex multiply | Verified against Q1.15 Python model | done |
| 4 | 256-point iterative FFT (radix-2 DIT) | Bit-exact vs `numpy.fft.fft` within Q1.15 tolerance (NMSE < 0.05) | done |
| 5 | Magnitude² + output path | End-to-end simulation functional | done |
| 6 | AXI4-Lite control + register map | Register read/write verified in simulation | done |
| 7 | Vivado integration + XDC constraints | First synthesis with reports | done |
| 8 | Timing closure at 100 MHz + bitstream | Timing closed; `.bit` + `.hwh` artifacts generated | done |
| 9 | FastAPI backend + WebSocket streaming | Mock-FPGA WS streaming at target rate | in progress |
| 10 | Next.js dashboard with waterfall canvas | 60 fps rendering, baseline UX | in progress |
| 11 | On-board benchmark on Zybo Z7-20 | RTL vs NumPy measured throughput published | in progress |

Synthesis artifacts (bitstream, hardware handoff, timing / utilization / power reports) are shipped under [`overlay/`](overlay/) and [`docs/reports/`](docs/reports/).

## Follow-up phases

SpectraCore-Z7 is the first node of a five-phase chain. Each phase is its own standalone repository:

| Phase | Repo | Scope |
|---|---|---|
| 1 | **spectracore-z7** *(this)* | Single-node FFT spectrum analyzer on Zybo Z7-20 |
| 2 | spectracognitive-z7 | On-FPGA signal classification via lightweight CNN inference |
| 3 | spectramesh-z7 | Multi-board coordination and shared spectral state |
| 4 | spectraswarm-z7 | Distributed spectral sensing swarm |
| 5 | spectraswarm-live | Live multi-node deployment and monitoring |

Each phase is designed to be defensible as an independent reference implementation; the chain is the longer-term narrative.
