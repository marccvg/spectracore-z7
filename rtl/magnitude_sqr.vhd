-- =============================================================================
-- magnitude_sqr.vhd — squared magnitude |X|² = I² + Q²
-- =============================================================================
-- Input: real and imaginary parts, Q1.15 (signed 16-bit)
-- Output: unsigned 32-bit power
--
-- Latency: 2 cycles (1 cycle per product + 1 cycle for the sum)
--
-- Returns I²+Q² directly (power) rather than √(I²+Q²) (magnitude): a hardware
-- square root is expensive, and dB visualization can apply log(power)/2 =
-- log(sqrt(power)) in the host if it needs amplitude in dB.
--
-- Output range:
--   Max input: ±32767 → max I² = 32767² = 1.073e9 ≈ 2^30
--   Max output: 2 · 2^30 = 2^31 → fits in unsigned 32-bit
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity magnitude_sqr is
    port (
        clk       : in  std_logic;
        valid_in  : in  std_logic;
        data_re   : in  signed(15 downto 0);
        data_im   : in  signed(15 downto 0);
        valid_out : out std_logic;
        power_out : out unsigned(31 downto 0)
    );
end entity;

architecture rtl of magnitude_sqr is
    signal re_sq_s1  : unsigned(31 downto 0) := (others => '0');
    signal im_sq_s1  : unsigned(31 downto 0) := (others => '0');
    signal valid_s1  : std_logic := '0';

    signal sum_s2    : unsigned(31 downto 0) := (others => '0');
    signal valid_s2  : std_logic := '0';
begin

    process (clk)
        variable re_sq : signed(31 downto 0);
        variable im_sq : signed(31 downto 0);
    begin
        if rising_edge(clk) then
            -- Stage 1: products (squares are non-negative → cast to unsigned)
            re_sq    := data_re * data_re;
            im_sq    := data_im * data_im;
            re_sq_s1 <= unsigned(re_sq);
            im_sq_s1 <= unsigned(im_sq);
            valid_s1 <= valid_in;

            -- Stage 2: sum
            sum_s2   <= re_sq_s1 + im_sq_s1;
            valid_s2 <= valid_s1;
        end if;
    end process;

    power_out <= sum_s2;
    valid_out <= valid_s2;

end architecture;
