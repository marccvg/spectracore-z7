"""Generator of twiddle factors W_N^k in Q1.15 for a 256-pt FFT.

W_N^k = exp(-j * 2*pi*k / N)   for k = 0 .. N/2 - 1

Only N/2 = 128 factors are needed because the radix-2 DIT FFT uses at most
k = 0 .. N/2 - 1 (the rest derive by symmetry).

Storage format per twiddle:
  real_q15 : signed 16-bit
  imag_q15 : signed 16-bit
  -> 32 bits total, stored as (imag << 16) | real (unsigned) for BRAM
"""
import numpy as np
from pathlib import Path

N_FFT = 256
N_TWIDDLES = N_FFT // 2  # 128


def generate_twiddles(n: int = N_FFT) -> np.ndarray:
    """Return a complex array of N/2 twiddles."""
    k = np.arange(n // 2)
    return np.exp(-2j * np.pi * k / n)


def quantize_q15(x: np.ndarray) -> np.ndarray:
    x_scaled = np.round(x * 32768.0)
    x_clipped = np.clip(x_scaled, -32768, 32767)
    return x_clipped.astype(np.int16)


def write_vhdl_package(twiddles_complex: np.ndarray, out_path: Path) -> None:
    """Emit a VHDL package with twiddles as an array of records (real, imag)."""
    real_q15 = quantize_q15(twiddles_complex.real)
    imag_q15 = quantize_q15(twiddles_complex.imag)

    lines = [
        "-- twiddle_coeffs_pkg.vhd -- AUTO-GENERATED from sim/golden/twiddle_coeffs.py",
        "-- DO NOT EDIT BY HAND. Regenerate with: python3 sim/golden/twiddle_coeffs.py",
        "",
        "library ieee;",
        "use ieee.std_logic_1164.all;",
        "use ieee.numeric_std.all;",
        "",
        "package twiddle_coeffs_pkg is",
        "",
        f"    constant N_TWIDDLES : integer := {N_TWIDDLES};",
        "",
        "    type twiddle_t is record",
        "        re : signed(15 downto 0);",
        "        im : signed(15 downto 0);",
        "    end record;",
        "",
        "    type twiddle_array_t is array (0 to N_TWIDDLES - 1) of twiddle_t;",
        "",
        "    constant TWIDDLES : twiddle_array_t := (",
    ]
    for k in range(N_TWIDDLES):
        re, im = int(real_q15[k]), int(imag_q15[k])
        comma = "," if k < N_TWIDDLES - 1 else ""
        lines.append(
            f"        {k:>3} => (re => to_signed({re:>6}, 16), im => to_signed({im:>6}, 16)){comma}"
        )
    lines += [
        "    );",
        "",
        "end package;",
        "",
    ]
    out_path.write_text("\n".join(lines))


def main():
    base = Path(__file__).resolve().parent.parent.parent
    twiddles = generate_twiddles(N_FFT)

    # Save for testbenches
    np.save(base / "sim" / "golden" / "twiddle_coeffs_complex.npy", twiddles)
    np.save(base / "sim" / "golden" / "twiddle_re_q15.npy", quantize_q15(twiddles.real))
    np.save(base / "sim" / "golden" / "twiddle_im_q15.npy", quantize_q15(twiddles.imag))
    print(f"✓ sim/golden/twiddle_*.npy")

    # Save VHDL
    write_vhdl_package(twiddles, base / "rtl" / "twiddle_coeffs_pkg.vhd")
    print(f"✓ rtl/twiddle_coeffs_pkg.vhd")

    # Verify key identities
    print(f"\nVerification:")
    print(f"  W_N^0 = {twiddles[0]} (expected: 1+0j)")
    print(f"  W_N^(N/4) = {twiddles[N_FFT//4]} (expected: 0-1j)")
    err_total = np.max(np.abs(quantize_q15(twiddles.real) / 32768.0 - twiddles.real))
    print(f"  Max real-part quantization error: {err_total:.3e}")


if __name__ == "__main__":
    main()
