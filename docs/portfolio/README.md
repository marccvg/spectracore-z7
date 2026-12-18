# Portfolio assets — SpectraCore-Z7

Images intended for freelance platforms (Malt, LinkedIn, project page). Each asset
is reproducible from source.

| File | What it is | Rebuild command |
|---|---|---|
| `block_diagram.dot` / `block_diagram.png` | Logical block diagram of the design. | `dot -Tpng -Gdpi=180 block_diagram.dot -o block_diagram.png` |
| `fft_demo.png` | Two-panel plot: cos @ bin 4 input → FFT magnitude peak at bin 4, log scale. | `python ../../sim/cocotb/plot_fft_portfolio.py` |
| `spectracore_malt_cover.png` | 1600×1200, 4-panel cover image (board photo, FFT plot, block diagram, cocotb pass). | `python make_composite.py` |
| `make_composite.py` | Composition script using Pillow. Expects a board photo at `/home/claude/WhatsApp Image 2026-12-18 at 17.53.00.jpeg`. Edit `BOARD_PHOTO` to change source. | — |

## Waveform screenshot (optional, GTKWave)

To obtain a GTKWave screenshot of the FFT testbench:

```bash
cd sim/cocotb
export PATH=/path/to/ghdl/bin:$PATH          # if GHDL not already on PATH
source /path/to/cocotb_venv/bin/activate      # cocotb >= 1.9
make sim MODULE=test_fft WAVES=1              # produces wave.ghw
gtkwave wave.ghw layout.gtkw                  # pre-populated layout
```

Then `File → Grab To File → PNG` in GTKWave, or use the OS screenshot tool on the
GTKWave window.

## Dependencies

- `python3 -m pip install matplotlib pillow numpy` (for the two Python scripts)
- `graphviz` (for `dot`)
- `gtkwave` (only for the waveform screenshot)
