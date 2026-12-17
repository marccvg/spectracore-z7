-- =============================================================================
-- hanning_window.vhd — streaming Hanning window, Q1.15
-- =============================================================================
-- Applies the Hanning coefficient w[n] to the incoming sample x[n]:
--     y[n] = x[n] * w[n]
--
-- Streaming interface: valid_in/data_in → valid_out/data_out with a deterministic
-- 2-cycle latency (1 cycle LUT read + 1 cycle multiplier).
--
-- Fixed-point Q1.15 (signed 16-bit) in and out.
-- Multiplication Q1.15 × Q1.15 = Q2.30, truncated to Q1.15 (bits [30:15]).
-- Truncation introduces a round-toward-zero bias; a production design would use
-- convergent rounding. For this phase the truncation is acceptable (characterized
-- in DECISIONS.md, D-003).
--
-- Internal counter wraps automatically at N_FFT=256. The coefficient applied
-- each cycle is HANNING_COEFS[counter]; the counter advances with valid_in.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.hanning_coeffs_pkg.all;

entity hanning_window is
    port (
        clk       : in  std_logic;
        rstn      : in  std_logic;
        -- streaming input
        valid_in  : in  std_logic;
        data_in   : in  signed(15 downto 0);
        -- streaming output
        valid_out : out std_logic;
        data_out  : out signed(15 downto 0);
        -- debug / observability
        bin_idx_o : out unsigned(7 downto 0)              -- current index (0..N-1)
    );
end entity;

architecture rtl of hanning_window is

    -- sample counter: advances on each valid_in, wraps at N-1
    signal bin_idx     : unsigned(7 downto 0) := (others => '0');

    -- Stage 1 (read + latch): coefficient from HANNING_COEFS[bin_idx]
    signal valid_s1    : std_logic := '0';
    signal data_s1     : signed(15 downto 0) := (others => '0');
    signal coef_s1     : signed(15 downto 0) := (others => '0');

    -- Stage 2 (multiplication Q1.15 × Q1.15 → Q2.30)
    signal valid_s2    : std_logic := '0';
    signal product_s2  : signed(31 downto 0) := (others => '0');

begin

    process (clk)
    begin
        if rising_edge(clk) then
            if rstn = '0' then
                bin_idx     <= (others => '0');
                valid_s1    <= '0';
                data_s1     <= (others => '0');
                coef_s1     <= (others => '0');
                valid_s2    <= '0';
                product_s2  <= (others => '0');
            else
                -- Stage 1: latch input + coefficient lookup
                valid_s1 <= valid_in;
                if valid_in = '1' then
                    data_s1 <= data_in;
                    coef_s1 <= HANNING_COEFS(to_integer(bin_idx));
                    if bin_idx = to_unsigned(N_FFT - 1, 8) then
                        bin_idx <= (others => '0');
                    else
                        bin_idx <= bin_idx + 1;
                    end if;
                end if;

                -- Stage 2: multiplication
                valid_s2   <= valid_s1;
                product_s2 <= data_s1 * coef_s1;
            end if;
        end if;
    end process;

    -- Q1.15 slice of the Q2.30 product: bit 31 = sign, bits [30:15] = magnitude
    data_out  <= product_s2(30 downto 15);
    valid_out <= valid_s2;
    bin_idx_o <= bin_idx;

end architecture;
