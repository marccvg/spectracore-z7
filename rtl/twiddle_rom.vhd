-- =============================================================================
-- twiddle_rom.vhd — synchronous ROM of twiddle factors W_N^k for the 256-pt FFT
-- =============================================================================
-- Interface: lookup by index (0..127).
--   addr     → twiddle index k
--   twid_re  → real part, Q1.15
--   twid_im  → imaginary part, Q1.15
--
-- Latency: 1 cycle (registered synchronous BRAM).
--
-- The 128 factors are pre-computed in twiddle_coeffs_pkg so Vivado infers them
-- as a BRAM with an init file.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.twiddle_coeffs_pkg.all;

entity twiddle_rom is
    port (
        clk      : in  std_logic;
        addr     : in  unsigned(6 downto 0);     -- 0..127 (7 bits for 128 entries)
        twid_re  : out signed(15 downto 0);
        twid_im  : out signed(15 downto 0)
    );
end entity;

architecture rtl of twiddle_rom is
    signal twid_re_r : signed(15 downto 0) := (others => '0');
    signal twid_im_r : signed(15 downto 0) := (others => '0');
begin

    process (clk)
    begin
        if rising_edge(clk) then
            twid_re_r <= TWIDDLES(to_integer(addr)).re;
            twid_im_r <= TWIDDLES(to_integer(addr)).im;
        end if;
    end process;

    twid_re <= twid_re_r;
    twid_im <= twid_im_r;

end architecture;
