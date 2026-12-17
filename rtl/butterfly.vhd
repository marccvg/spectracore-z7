-- =============================================================================
-- butterfly.vhd — radix-2 DIT butterfly
-- =============================================================================
-- Radix-2 Decimation-In-Time:
--   A' = A + B·W
--   B' = A - B·W
--
-- where W is the complex twiddle factor.
--
-- Pipeline:
--   Stage 0: B·W via complex_mult (2 cycles latency)
--   Stage 1: A±(B·W) with 17-bit sign extension + arithmetic shift right 1
--            (simple DIT block floating-point)
--
-- Latency:
--   - Internal: 3 cycles (input → out_*_r + valid_r asserted on the same edge)
--   - Observed by a registered downstream consumer: 4 cycles effective, since
--     `valid_out <= valid_r` is registered. fft_radix2 compensates by delaying
--     addr_X_d by 4 stages (not 3). Any downstream FSM should count 4 cycles
--     end-to-end.
--
-- Scaling: /2 per stage (simple DIT block floating-point).
--   Operands enter as signed(15:0) Q1.15. Adds/subs are widened to signed(16:0)
--   to capture the carry; then `(16 downto 1)` is an arithmetic right shift by
--   one. After N_STAGES=8 the output is scaled by 1/256 — equivalent to an
--   FFT normalized by N. Trade-off: 1 LSB of precision lost per stage
--   (truncation floor). A richer alternative is adaptive block floating-point
--   with an exponent tag (not implemented here).
--
-- A ↔ B·W alignment:
--   The shift register `a_re_d / a_im_d` runs every cycle, NOT gated by
--   valid_in. That is correct because complex_mult also computes every cycle
--   and uses valid_in as a tag that travels alongside the data. Both paths
--   have the same fixed 2-cycle latency, so they stay aligned even if
--   valid_in has gaps. Verified in sim/cocotb/test_butterfly.py with random
--   vectors.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity butterfly is
    port (
        clk      : in  std_logic;
        valid_in : in  std_logic;
        -- inputs
        a_re     : in  signed(15 downto 0);
        a_im     : in  signed(15 downto 0);
        b_re     : in  signed(15 downto 0);
        b_im     : in  signed(15 downto 0);
        w_re     : in  signed(15 downto 0);
        w_im     : in  signed(15 downto 0);
        -- outputs
        valid_out: out std_logic;
        out_a_re : out signed(15 downto 0);
        out_a_im : out signed(15 downto 0);
        out_b_re : out signed(15 downto 0);
        out_b_im : out signed(15 downto 0)
    );
end entity;

architecture rtl of butterfly is
    -- A / A_im delay line matching complex_mult latency (2 cycles)
    type delay_t is array (0 to 1) of signed(15 downto 0);
    signal a_re_d : delay_t := (others => (others => '0'));
    signal a_im_d : delay_t := (others => (others => '0'));

    -- complex_mult output (B*W)
    signal bw_re     : signed(15 downto 0);
    signal bw_im     : signed(15 downto 0);
    signal bw_valid  : std_logic;

    -- final stage: A ± (B*W)
    signal out_a_re_r : signed(15 downto 0) := (others => '0');
    signal out_a_im_r : signed(15 downto 0) := (others => '0');
    signal out_b_re_r : signed(15 downto 0) := (others => '0');
    signal out_b_im_r : signed(15 downto 0) := (others => '0');
    signal valid_r    : std_logic := '0';

begin

    -- B*W via complex multiplier (2-cycle latency)
    cmult_inst: entity work.complex_mult
        port map (
            clk       => clk,
            valid_in  => valid_in,
            a_re      => b_re,
            a_im      => b_im,
            b_re      => w_re,
            b_im      => w_im,
            valid_out => bw_valid,
            p_re      => bw_re,
            p_im      => bw_im
        );

    -- 2-cycle delay of A to align with the complex_mult output
    process (clk)
    begin
        if rising_edge(clk) then
            a_re_d(0) <= a_re;
            a_re_d(1) <= a_re_d(0);
            a_im_d(0) <= a_im;
            a_im_d(1) <= a_im_d(0);
        end if;
    end process;

    -- Final stage: adds / subs with /2 scaling (DIT block floating-point).
    -- Operands are signed(15:0) Q1.15 each. The add is widened to 17 bits to
    -- capture the carry, then an arithmetic right shift by 1 (divide by 2)
    -- truncates back to 16 bits. This prevents cumulative overflow: after
    -- N_STAGES=8 the output is scaled by 1/256, equivalent to an FFT
    -- normalized by N. For a real FFT with DC=1.0 Q1.15, bin 0 of the output
    -- equals the original DC.
    process (clk)
        variable sum_a_re, sum_a_im : signed(16 downto 0);
        variable sum_b_re, sum_b_im : signed(16 downto 0);
    begin
        if rising_edge(clk) then
            if bw_valid = '1' then
                sum_a_re := resize(a_re_d(1), 17) + resize(bw_re, 17);
                sum_a_im := resize(a_im_d(1), 17) + resize(bw_im, 17);
                sum_b_re := resize(a_re_d(1), 17) - resize(bw_re, 17);
                sum_b_im := resize(a_im_d(1), 17) - resize(bw_im, 17);
                -- arithmetic shift right by 1, truncate [16:1]
                out_a_re_r <= sum_a_re(16 downto 1);
                out_a_im_r <= sum_a_im(16 downto 1);
                out_b_re_r <= sum_b_re(16 downto 1);
                out_b_im_r <= sum_b_im(16 downto 1);
            end if;
            valid_r <= bw_valid;
        end if;
    end process;

    out_a_re  <= out_a_re_r;
    out_a_im  <= out_a_im_r;
    out_b_re  <= out_b_re_r;
    out_b_im  <= out_b_im_r;
    valid_out <= valid_r;

end architecture;
