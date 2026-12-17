-- =============================================================================
-- complex_mult.vhd — Q1.15 × Q1.15 → Q1.15 complex multiplier
-- =============================================================================
-- (a + jb) × (c + jd) = (ac - bd) + j(ad + bc)
--
-- Latency: 2 cycles
--   Cycle 1: 4 parallel products (ac, bd, ad, bc)
--   Cycle 2: adds + truncate / saturate back to Q1.15
--
-- Resource usage (confirmed post-synth, Vivado on xc7z020):
--   - 4 DSP48E1 per instance (one per multiply)
--   - The full design uses a single shared instance (iterative FFT)
--   - Alternative: Karatsuba (3 mults + 5 adds) saves one DSP but needs 17-bit
--     pre-sums that do not pack efficiently into the DSP48. See DECISIONS.md.
--
-- Pipeline style:
--   The 4 multiplies run unconditionally every cycle; valid_in is carried
--   alongside as a tag and the downstream consumer filters with valid_out.
--   This keeps control logic minimal, leaves clock-gating to the DSP48, and
--   yields predictable timing closure.
--
-- Hardening applied:
--   1. Adders are extended to signed(32 downto 0) = Q3.30 via resize, removing
--      the corner-case overflow when both products approach ±2^30.
--   2. Arithmetic saturation on the final truncation: when |result| > ±1.0 in
--      Q1.15 (detected by comparing the top three bits [32:30]) we clip to
--      ±32767 instead of silently corrupting the sign.
--
-- Intentional choices (not bugs):
--   A. No explicit reset: registers are initialized with `:= (others => '0')`.
--      Vivado maps this to the configuration-load initial value for 7-series
--      FPGAs (UG901). The 2-stage pipeline flushes on its own with valid_in=0.
--      Not portable to Intel/Lattice without modification.
--   B. valid_in does not gate the multipliers: the DSP48s compute every cycle
--      and valid_out signals data validity.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity complex_mult is
    port (
        clk      : in  std_logic;
        valid_in : in  std_logic;
        a_re     : in  signed(15 downto 0);    -- Q1.15
        a_im     : in  signed(15 downto 0);
        b_re     : in  signed(15 downto 0);
        b_im     : in  signed(15 downto 0);
        valid_out: out std_logic;
        p_re     : out signed(15 downto 0);    -- Q1.15
        p_im     : out signed(15 downto 0)
    );
end entity;

architecture rtl of complex_mult is
    -- Stage 1: Q2.30 products (32-bit signed)
    signal ac_s1 : signed(31 downto 0) := (others => '0');
    signal bd_s1 : signed(31 downto 0) := (others => '0');
    signal ad_s1 : signed(31 downto 0) := (others => '0');
    signal bc_s1 : signed(31 downto 0) := (others => '0');
    signal valid_s1 : std_logic := '0';

    -- Stage 2: adds widened to 33 bits (Q3.30) to absorb the extra bit.
    --   Product range: signed(31 downto 0) Q2.30, values in [-2.0, +2.0]
    --   Sum range:     signed(32 downto 0) Q3.30, values in [-4.0, +4.0]
    signal re_s2 : signed(32 downto 0) := (others => '0');
    signal im_s2 : signed(32 downto 0) := (others => '0');
    signal valid_s2 : std_logic := '0';
begin

    process (clk)
    begin
        if rising_edge(clk) then
            -- Stage 1: parallel multiplies
            ac_s1    <= a_re * b_re;
            bd_s1    <= a_im * b_im;
            ad_s1    <= a_re * b_im;
            bc_s1    <= a_im * b_re;
            valid_s1 <= valid_in;

            -- Stage 2: Q2.30 + Q2.30 → Q3.30, resized to 33 bits so the
            -- overflow bit in the extreme case (both products ≈ ±2^30) is kept.
            re_s2    <= resize(ac_s1, 33) - resize(bd_s1, 33);
            im_s2    <= resize(ad_s1, 33) + resize(bc_s1, 33);
            valid_s2 <= valid_s1;
        end if;
    end process;

    -- Truncate Q3.30 → Q1.15 with overflow detection + saturation.
    --
    -- re_s2 is signed(32 downto 0). The top three bits [32:30] are the sign
    -- extension + the integer bit. If all three match, the value is in Q1.15
    -- range → truncate. If they differ, overflow → saturate to the matching
    -- extreme (max positive or max negative).
    --
    -- Q3.30 bits: [32]=sign, [31]=±2, [30]=±1, [29..0]=fraction.
    -- A valid Q1.15 requires [32] = [31] = [30]; we then take [30..15].
    p_re <= to_signed( 32767, 16) when (re_s2(32) = '0' and
                                        (re_s2(31) /= '0' or re_s2(30) /= '0'))
        else to_signed(-32768, 16) when (re_s2(32) = '1' and
                                        (re_s2(31) /= '1' or re_s2(30) /= '1'))
        else re_s2(30 downto 15);

    p_im <= to_signed( 32767, 16) when (im_s2(32) = '0' and
                                        (im_s2(31) /= '0' or im_s2(30) /= '0'))
        else to_signed(-32768, 16) when (im_s2(32) = '1' and
                                        (im_s2(31) /= '1' or im_s2(30) /= '1'))
        else im_s2(30 downto 15);

    valid_out <= valid_s2;

end architecture;
