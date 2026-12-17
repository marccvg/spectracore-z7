-- =============================================================================
-- signal_generator.vhd — DDS sine generator
-- =============================================================================
-- Basic Direct Digital Synthesis:
--   - 32-bit phase accumulator (sub-Hz resolution at 100 MHz)
--   - 256-entry Q1.15 sine LUT built at elaboration time
--   - signed 16-bit output (Q1.15)
--
-- Output frequency:
--   f_out = (phase_inc * f_clk) / 2^32
--   e.g. f_clk=100 MHz, f_out=10 kHz → phase_inc = 10000 * 2^32 / 100e6 = 429497
--
-- No internal noise source: the generator emits a pure sine. Noise injection
-- is left to the testbench (or to gating valid_in across intervals).
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;    -- for sin() in the LUT elaboration

entity signal_generator is
    port (
        clk         : in  std_logic;
        rstn        : in  std_logic;
        enable      : in  std_logic;                        -- '1' emits one sample per cycle
        phase_inc   : in  unsigned(31 downto 0);            -- phase increment per cycle
        valid_out   : out std_logic;
        data_out    : out signed(15 downto 0)
    );
end entity;

architecture rtl of signal_generator is

    signal phase_acc : unsigned(31 downto 0) := (others => '0');

    -- Sine LUT (256 Q1.15 entries). Indexed by the top 8 bits of phase_acc.
    type sine_lut_t is array (0 to 255) of signed(15 downto 0);

    function build_sine_lut return sine_lut_t is
        variable lut : sine_lut_t;
        variable val : real;
    begin
        for i in 0 to 255 loop
            val := sin(2.0 * 3.14159265358979 * real(i) / 256.0);
            -- Q1.15: scale by 32767 (no clipping on peak)
            lut(i) := to_signed(integer(val * 32767.0), 16);
        end loop;
        return lut;
    end function;

    constant SINE_LUT : sine_lut_t := build_sine_lut;

    signal valid_r : std_logic := '0';
    signal data_r  : signed(15 downto 0) := (others => '0');

begin

    process (clk)
    begin
        if rising_edge(clk) then
            if rstn = '0' then
                phase_acc <= (others => '0');
                valid_r   <= '0';
                data_r    <= (others => '0');
            elsif enable = '1' then
                phase_acc <= phase_acc + phase_inc;
                data_r    <= SINE_LUT(to_integer(phase_acc(31 downto 24)));
                valid_r   <= '1';
            else
                valid_r <= '0';
            end if;
        end if;
    end process;

    data_out  <= data_r;
    valid_out <= valid_r;

end architecture;
