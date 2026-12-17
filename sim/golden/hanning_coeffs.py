"""Generator of Hanning window coefficients in Q1.15 format.

Produces two outputs:
1. coeffs_q15.npy -- numpy array for use in testbenches (golden model)
2. hanning_coeffs_pkg.vhd -- VHDL package with the coefficients as constants

Q1.15 format:
  signed 16-bit, range [-32768, 32767], representing [-1.0, 0.9999695]
  Resolution: 2^-15 = 3.0518e-5

Hanning formula:
  w[n] = 0.5 * (1 - cos(2*pi*n/(N-1)))   for n = 0..N-1
  Range: [0.0, 1.0] -> maps to Q1.15 [0, 32767]
"""
import numpy as np
from pathlib import Path


N_FFT = 256  # FFT window length


def generate_hanning_coeffs(n: int = N_FFT) -> np.ndarray:
    """Generate the float64 Hanning coefficients (reference)."""
    return 0.5 * (1.0 - np.cos(2 * np.pi * np.arange(n) / (n - 1)))


def quantize_q15(x: np.ndarray) -> np.ndarray:
    """Quantize a float array to signed int16 Q1.15.

    - Valid range [-1.0, 1.0)
    - Clipped to [-32768, 32767]
    """
    x_scaled = np.round(x * 32768.0)
    x_clipped = np.clip(x_scaled, -32768, 32767)
    return x_clipped.astype(np.int16)


def write_vhdl_package(coeffs_q15: np.ndarray, out_path: Path) -> None:
    """Emit a VHDL package with the coefficients as a constant array."""
    lines = [
        "-- hanning_coeffs_pkg.vhd -- AUTO-GENERATED from sim/golden/hanning_coeffs.py",
        "-- DO NOT EDIT BY HAND. Regenerate with: python3 sim/golden/hanning_coeffs.py",
        "",
        "library ieee;",
        "use ieee.std_logic_1164.all;",
        "use ieee.numeric_std.all;",
        "",
        "package hanning_coeffs_pkg is",
        "",
        f"    constant N_FFT : integer := {len(coeffs_q15)};",
        "",
        "    type hanning_coef_array_t is array (0 to N_FFT - 1) of signed(15 downto 0);",
        "",
        "    constant HANNING_COEFS : hanning_coef_array_t := (",
    ]
    for i, c in enumerate(coeffs_q15):
        comma = "," if i < len(coeffs_q15) - 1 else ""
        lines.append(f"        {i:>3} => to_signed({int(c):>6}, 16){comma}")
    lines += [
        "    );",
        "",
        "end package;",
        "",
    ]
    out_path.write_text("\n".join(lines))


def main():
    base = Path(__file__).resolve().parent.parent.parent  # spectracore-z7/

    coeffs_float = generate_hanning_coeffs(N_FFT)
    coeffs_q15 = quantize_q15(coeffs_float)

    # Save .npy for testbenches
    npy_path = base / "sim" / "golden" / "hanning_coeffs_q15.npy"
    np.save(npy_path, coeffs_q15)
    print(f"✓ {npy_path.relative_to(base)}")

    # Save VHDL package
    vhd_path = base / "rtl" / "hanning_coeffs_pkg.vhd"
    write_vhdl_package(coeffs_q15, vhd_path)
    print(f"✓ {vhd_path.relative_to(base)}")

    # Metrics
    print(f"\nMetrics:")
    print(f"  N = {N_FFT}")
    print(f"  Max float: {coeffs_float.max():.6f} -> Q1.15: {coeffs_q15.max()}")
    print(f"  Min float: {coeffs_float.min():.6f} -> Q1.15: {coeffs_q15.min()}")
    print(f"  Mean float: {coeffs_float.mean():.6f}")
    err = coeffs_q15.astype(np.float64) / 32768.0 - coeffs_float
    print(f"  RMS quantization error: {np.sqrt(np.mean(err**2)):.3e}")


if __name__ == "__main__":
    main()
