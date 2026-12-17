-- =============================================================================
-- spectrum_buffer.vhd — dual-port BRAM, 256 × 32-bit, holds the spectrum
-- =============================================================================
-- Port A (write): driven by the FFT + magnitude pipeline
-- Port B (read):  read by the AXI4-Lite slave for the ARM
--
-- Vivado infers this as one 36 Kb BRAM configured as 256 × 32 bits.
--
-- Single clock on both ports. For a true cross-domain variant (e.g. an
-- external sampling clock) switch to a dual-clock BRAM with clk_a / clk_b.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spectrum_buffer is
    port (
        clk      : in  std_logic;
        -- Port A (write)
        wr_en    : in  std_logic;
        wr_addr  : in  unsigned(7 downto 0);
        wr_data  : in  unsigned(31 downto 0);
        -- Port B (read, registered)
        rd_addr  : in  unsigned(7 downto 0);
        rd_data  : out unsigned(31 downto 0)
    );
end entity;

architecture rtl of spectrum_buffer is
    type mem_t is array (0 to 255) of unsigned(31 downto 0);
    signal mem : mem_t := (others => (others => '0'));
    attribute ram_style : string;
    attribute ram_style of mem : signal is "block";

    signal rd_data_r : unsigned(31 downto 0) := (others => '0');
begin

    process (clk)
    begin
        if rising_edge(clk) then
            if wr_en = '1' then
                mem(to_integer(wr_addr)) <= wr_data;
            end if;
            rd_data_r <= mem(to_integer(rd_addr));
        end if;
    end process;

    rd_data <= rd_data_r;

end architecture;
