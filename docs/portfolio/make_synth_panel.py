"""Parse post-synth utilization and timing reports, produce a portfolio panel.

Reads:
    build/post_synth_utilization.rpt
    build/post_synth_timing.rpt
    build/post_impl_utilization.rpt   (preferred over synth if present)
    build/post_impl_timing.rpt

Writes:
    docs/portfolio/synth_panel.png   (800 x 600, same aspect as cover panels)

Behavior:
- Prefers impl reports (post-route) if both exist, since those are what the
  bitstream actually reflects.
- Extracts LUT, FF, DSP, BRAM utilization vs device capacity.
- Extracts WNS / WHS from timing summary -> timing-met verdict.
- Falls back gracefully if a report is missing; prints 'N/A' and warns.
"""
from __future__ import annotations

import re
from pathlib import Path
from typing import Optional

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]
BUILD = REPO / "build"

PANEL_W, PANEL_H = 1600, 1200
BG = (18, 24, 38)
HEAD = (99, 179, 237)
OK = (104, 211, 145)
WARN = (236, 201, 75)
FAIL = (235, 72, 65)
TXT = (224, 230, 240)
MUTED = (140, 150, 170)


def load_font(size: int, bold: bool = False) -> ImageFont.ImageFont:
    name = "DejaVuSans-Bold.ttf" if bold else "DejaVuSansMono.ttf"
    for p in (
        f"/usr/share/fonts/truetype/dejavu/{name}",
        "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
    ):
        if Path(p).exists():
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


FONT_TITLE = load_font(44, bold=True)
FONT_SUBTITLE = load_font(28)
FONT_BODY = load_font(32)
FONT_NUM = load_font(56, bold=True)
FONT_SMALL = load_font(24)


def parse_utilization(path: Path) -> dict[str, tuple[int, int, float]]:
    """Return {resource: (used, available, pct)} for LUT, FF, DSP, BRAM."""
    out = {}
    if not path.exists():
        return out
    text = path.read_text(errors="ignore")

    # Vivado report_utilization row:
    # | Site Type | Used | Fixed | Prohibited | Available | Util% |
    # | Slice LUTs | 35123 | 0 | 0 | 53200 | 66.02 |
    #          cap1     cap(skip fixed)(skip prohibited)   cap2     cap3
    patterns = {
        "LUT":  r"\|\s*Slice LUTs\*?\s*\|\s*(\d+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|\s*([\d.]+)\s*\|",
        "FF":   r"\|\s*Slice Registers\s*\|\s*(\d+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|\s*([\d.]+)\s*\|",
        "DSP":  r"\|\s*DSPs\s*\|\s*(\d+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|\s*([\d.]+)\s*\|",
        "BRAM": r"\|\s*Block RAM Tile\s*\|\s*([\d.]+)\s*\|\s*\d+\s*\|\s*\d+\s*\|\s*(\d+)\s*\|\s*([\d.]+)\s*\|",
    }
    for k, p in patterns.items():
        m = re.search(p, text)
        if m:
            used = float(m.group(1))
            avail = int(m.group(2))
            pct = float(m.group(3))
            out[k] = (used, avail, pct)
    return out


def parse_timing(path: Path) -> dict[str, Optional[float]]:
    """Return {WNS, WHS, TNS, THS} in ns, or None if missing."""
    out = {"WNS": None, "WHS": None, "TNS": None, "THS": None}
    if not path.exists():
        return out
    text = path.read_text(errors="ignore")

    # Design Timing Summary in Vivado is a single wide row:
    #     WNS(ns)   TNS(ns)  TNS Failing EP  TNS Total EP    WHS(ns)   THS(ns) ...
    #     -------   -------  ---------------  -----------    -------   -------
    #       0.054     0.000                0         20725     0.049     0.000 ...
    m = re.search(
        r"WNS\(ns\).*?WHS\(ns\).*?\n[-\s]+\n\s+"
        r"(-?[\d.]+)\s+(-?[\d.]+)\s+\d+\s+\d+\s+"
        r"(-?[\d.]+)\s+(-?[\d.]+)",
        text,
        re.DOTALL,
    )
    if m:
        out["WNS"] = float(m.group(1))
        out["TNS"] = float(m.group(2))
        out["WHS"] = float(m.group(3))
        out["THS"] = float(m.group(4))
    return out


def pick_reports() -> tuple[Path, Path, str]:
    """Prefer post_impl_* if present (reflect routed design), else post_synth_*."""
    for stage in ("impl", "synth"):
        u = BUILD / f"post_{stage}_utilization.rpt"
        t = BUILD / f"post_{stage}_timing.rpt"
        if u.exists() and t.exists():
            return u, t, stage
    return (
        BUILD / "post_synth_utilization.rpt",
        BUILD / "post_synth_timing.rpt",
        "synth",
    )


def draw_bar(draw: ImageDraw.ImageDraw, x: int, y: int, w: int, pct: float, color):
    track_h = 16
    draw.rectangle([x, y, x + w, y + track_h], fill=(44, 52, 68))
    fill_w = max(2, int(w * min(pct, 100) / 100))
    draw.rectangle([x, y, x + fill_w, y + track_h], fill=color)


def render(util: dict, timing: dict, stage: str) -> Image.Image:
    img = Image.new("RGB", (PANEL_W, PANEL_H), BG)
    d = ImageDraw.Draw(img)

    # Title
    label = "Post-implementation (routed)" if stage == "impl" else "Post-synthesis"
    d.text((56, 44), "Vivado 2026.1  —  xc7z020clg400-1", font=FONT_TITLE, fill=HEAD)
    d.text((56, 116), label, font=FONT_SUBTITLE, fill=MUTED)

    # Resource usage grid
    y = 220
    d.text((56, y), "Resource utilization", font=FONT_BODY, fill=TXT)
    y += 72

    row_h = 144
    col_w = 760
    for i, key in enumerate(("LUT", "FF", "DSP", "BRAM")):
        if key in util:
            used, avail, pct = util[key]
            used_s = f"{int(used) if used == int(used) else used:,.0f}"
            avail_s = f"{avail:,}"
            color = OK if pct < 50 else WARN if pct < 80 else FAIL
        else:
            used_s, avail_s, pct, color = "N/A", "N/A", 0, MUTED

        col_x = 56 + (i % 2) * col_w
        col_y = y + (i // 2) * row_h

        d.text((col_x, col_y), key, font=FONT_SUBTITLE, fill=MUTED)
        d.text((col_x, col_y + 32), f"{used_s}", font=FONT_NUM, fill=color)
        d.text((col_x + 220, col_y + 56), f"/ {avail_s}   ({pct:.1f}%)", font=FONT_SUBTITLE, fill=TXT)
        draw_bar(d, col_x, col_y + 116, col_w - 80, pct, color)

    # Timing block
    y = 720
    d.text((56, y), "Timing summary", font=FONT_BODY, fill=TXT)
    y += 72

    wns = timing.get("WNS")
    whs = timing.get("WHS")

    def timing_line(label, value, unit="ns"):
        return f"{label}  =  {value:+.3f} {unit}" if value is not None else f"{label}  =  N/A"

    if wns is not None:
        met = wns >= 0
        verdict = "Timing MET  ✓" if met else "Timing NOT MET  ✗"
        verdict_color = OK if met else FAIL
        d.text((56, y), verdict, font=FONT_TITLE, fill=verdict_color)
        y += 72
    else:
        d.text((56, y), "Timing report not available", font=FONT_TITLE, fill=MUTED)
        y += 72

    d.text((56, y), timing_line("WNS", wns), font=FONT_BODY, fill=TXT)
    y += 52
    d.text((56, y), timing_line("WHS", whs), font=FONT_BODY, fill=TXT)
    y += 52

    # Footer
    d.text(
        (56, PANEL_H - 80),
        "Clock: 100 MHz (FCLK_CLK0 from PS7)   ·   target: Zybo Z7-20   ·   bitstream generated",
        font=FONT_SMALL,
        fill=MUTED,
    )
    return img


def main():
    util_path, timing_path, stage = pick_reports()
    util = parse_utilization(util_path)
    timing = parse_timing(timing_path)

    if not util:
        print(f"WARNING: no utilization numbers parsed from {util_path}")
    if timing.get("WNS") is None:
        print(f"WARNING: no timing numbers parsed from {timing_path}")

    img = render(util, timing, stage)
    out = HERE / "synth_panel.png"
    img.save(out, "PNG", optimize=True)
    print(f"Wrote {out}  ({img.width}x{img.height})  stage={stage}")
    print(f"  util:   {util}")
    print(f"  timing: {timing}")


if __name__ == "__main__":
    main()
