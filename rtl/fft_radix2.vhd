-- =============================================================================
-- fft_radix2.vhd — 256-pt radix-2 DIT iterative FFT
-- =============================================================================
-- Iterative architecture (vs fully pipelined):
--   - 1 shared butterfly unit
--   - 1 dual-port BRAM of 256 complex words (32-bit each = 256 × 32 = 8 Kbit)
--   - 1 twiddle_rom with 128 entries
--   - Control FSM iterating 8 stages × 128 butterflies per stage
--
-- Protocol:
--   1. start=1 → begins loading 256 samples via valid_in/data_in, one per cycle
--   2. After 256 samples, the FSM runs the 8 butterfly stages
--   3. When finished, done=1 for one cycle and the core returns to IDLE
--   4. Downstream module (ARM or magnitude pipeline) reads via
--      read_addr / read_re / read_im
--
-- Total latency:
--   - Load: 256 cycles
--   - Compute: 8 stages × 128 butterflies × ~5 cycles/butterfly (incl. memory)
--     ≈ 8 × 128 × 5 = 5120 cycles
--   - Total: ~5400 cycles per FFT = 54 µs @ 100 MHz
--   - Throughput: ~18 500 FFT/s
--
-- Real-only input: only the real part is driven from outside; the imaginary
-- part is zero at load time. Fine for spectrum analysis of real signals.
--
-- Bit-reversal:
-- An iterative DIT with growing block_size (2→N) expects a bit-reversed input
-- and produces an in-order output. Bit-reversal is therefore applied during
-- LOAD (write address) and the result is read in natural order after the 8
-- stages complete, matching the canonical Cooley–Tukey radix-2 DIT convention.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity fft_radix2 is
    port (
        clk       : in  std_logic;
        rstn      : in  std_logic;
        -- control
        start     : in  std_logic;                 -- one-cycle pulse to begin loading
        done      : out std_logic;                 -- one-cycle pulse when compute finishes
        busy      : out std_logic;
        -- streaming input (256 consecutive samples after start)
        valid_in  : in  std_logic;
        data_in   : in  signed(15 downto 0);       -- Q1.15, real part only
        ready_in  : out std_logic;                 -- high while LOAD accepts samples
        -- memory output (in-order read after done)
        read_addr : in  unsigned(7 downto 0);      -- 0..255
        read_re   : out signed(15 downto 0);
        read_im   : out signed(15 downto 0)
    );
end entity;

architecture rtl of fft_radix2 is

    ------------------------------------------------------------------
    -- Main storage: 256 × 32 bits (16 re + 16 im)
    ------------------------------------------------------------------
    type cmem_t is array (0 to 255) of signed(31 downto 0);
    -- layout: bits[31:16] = imag, bits[15:0] = real
    signal mem : cmem_t := (others => (others => '0'));

    -- Force BRAM inference. Without this attribute Vivado mapped the memory
    -- to distributed LUTRAM, blowing up LUT usage and failing timing. With
    -- "block" it collapses to one BRAM and timing closes comfortably.
    attribute ram_style : string;
    attribute ram_style of mem : signal is "block";

    ------------------------------------------------------------------
    -- Helper: 8-bit bit-reverse
    ------------------------------------------------------------------
    function bit_reverse_8(x : unsigned(7 downto 0)) return unsigned is
        variable r : unsigned(7 downto 0);
    begin
        for i in 0 to 7 loop
            r(i) := x(7 - i);
        end loop;
        return r;
    end function;

    ------------------------------------------------------------------
    -- Main FSM
    ------------------------------------------------------------------
    type state_t is (IDLE, LOAD, STAGE_ITER, DRAIN, DONE_PULSE);
    signal state : state_t := IDLE;

    signal load_idx  : unsigned(7 downto 0) := (others => '0');
    signal stage     : unsigned(3 downto 0) := (others => '0');  -- 0..7
    signal bf_idx    : unsigned(7 downto 0) := (others => '0');  -- 0..127 within stage
    signal drain_cnt : unsigned(2 downto 0) := (others => '0');  -- drain cycle counter

    -- Pair addresses for the current butterfly:
    --   At stage k, block_size = 2^(k+1), half_block = 2^k
    --   Pair = (base + i, base + i + half_block), i in 0..half_block-1
    signal bf_addr_a : unsigned(7 downto 0);
    signal bf_addr_b : unsigned(7 downto 0);
    signal bf_tw_idx : unsigned(6 downto 0);

    ------------------------------------------------------------------
    -- Interfaces to butterfly + twiddle_rom
    ------------------------------------------------------------------
    signal bf_valid_in  : std_logic := '0';
    signal bf_a_re, bf_a_im : signed(15 downto 0) := (others => '0');
    signal bf_b_re, bf_b_im : signed(15 downto 0) := (others => '0');
    signal tw_re, tw_im     : signed(15 downto 0);

    signal bf_valid_out : std_logic;
    signal bf_out_a_re, bf_out_a_im : signed(15 downto 0);
    signal bf_out_b_re, bf_out_b_im : signed(15 downto 0);

    -- Pipeline: bf_addr_a/b must be remembered until bf_valid_out arrives.
    -- Effective latency from the FSM's point of view = 4 cycles (butterfly 3
    -- cycles + 1 cycle for the registered `valid_r` to be visible in the FSM
    -- process on the next rising edge). The shift register has 4 stages and
    -- addr_X_d(3) drives the write-back.
    type addr_delay_t is array (0 to 3) of unsigned(7 downto 0);
    signal addr_a_d : addr_delay_t := (others => (others => '0'));
    signal addr_b_d : addr_delay_t := (others => (others => '0'));

    ------------------------------------------------------------------
    -- Auxiliary signals
    ------------------------------------------------------------------
    signal done_r : std_logic := '0';
    signal busy_r : std_logic := '0';

    constant N          : integer := 256;
    constant HALF_N     : integer := 128;
    constant N_STAGES   : integer := 8;

begin

    -- sub-instances
    tw_inst: entity work.twiddle_rom
        port map (
            clk     => clk,
            addr    => bf_tw_idx,
            twid_re => tw_re,
            twid_im => tw_im
        );

    bf_inst: entity work.butterfly
        port map (
            clk       => clk,
            valid_in  => bf_valid_in,
            a_re      => bf_a_re,
            a_im      => bf_a_im,
            b_re      => bf_b_re,
            b_im      => bf_b_im,
            w_re      => tw_re,
            w_im      => tw_im,
            valid_out => bf_valid_out,
            out_a_re  => bf_out_a_re,
            out_a_im  => bf_out_a_im,
            out_b_re  => bf_out_b_re,
            out_b_im  => bf_out_b_im
        );

    -- Pair addresses inside the current stage
    --   block_size = 2^(stage+1), half = 2^stage
    --   block_base = (bf_idx / half) * block_size
    --   offset     = bf_idx mod half
    --   addr_a = block_base + offset
    --   addr_b = block_base + offset + half
    -- For powers of two this reduces to a mask + shifts.
    process (stage, bf_idx)
        variable half       : unsigned(7 downto 0);
        variable blk_size   : unsigned(8 downto 0);
        variable blk_mask   : unsigned(7 downto 0);
        variable block_base : unsigned(7 downto 0);
        variable offset     : unsigned(7 downto 0);
    begin
        half       := to_unsigned(2 ** to_integer(stage), 8);
        blk_size   := to_unsigned(2 ** (to_integer(stage) + 1), 9);

        offset     := bf_idx and (half - 1);
        block_base := (bf_idx srl to_integer(stage)) sll (to_integer(stage) + 1);

        bf_addr_a <= block_base + offset;
        bf_addr_b <= block_base + offset + half;

        -- Twiddle index: offset * (N / block_size) = offset << (7 - stage)
        -- stage=0 → tw_idx=0; stage=7 → tw_idx=offset ∈ [0,127]
        bf_tw_idx <= resize(offset sll (7 - to_integer(stage)), 7);
    end process;

    -- Main FSM
    process (clk)
    begin
        if rising_edge(clk) then
            if rstn = '0' then
                state       <= IDLE;
                load_idx    <= (others => '0');
                stage       <= (others => '0');
                bf_idx      <= (others => '0');
                bf_valid_in <= '0';
                done_r      <= '0';
                busy_r      <= '0';
            else
                done_r <= '0';   -- one-cycle pulse default

                case state is

                    when IDLE =>
                        busy_r <= '0';
                        bf_valid_in <= '0';
                        if start = '1' then
                            state    <= LOAD;
                            load_idx <= (others => '0');
                            busy_r   <= '1';
                        end if;

                    when LOAD =>
                        if valid_in = '1' then
                            -- iterative DIT expects bit-reversed input →
                            -- write sample i into memory[bit_reverse(i)]
                            mem(to_integer(bit_reverse_8(load_idx))) <=
                                signed'(x"0000") & data_in;
                            if load_idx = to_unsigned(N - 1, 8) then
                                state    <= STAGE_ITER;
                                stage    <= (others => '0');
                                bf_idx   <= (others => '0');
                            else
                                load_idx <= load_idx + 1;
                            end if;
                        end if;

                    when STAGE_ITER =>
                        -- One new butterfly dispatched per cycle; writes
                        -- previously-dispatched result when it comes back.
                        bf_a_re <= mem(to_integer(bf_addr_a))(15 downto 0);
                        bf_a_im <= mem(to_integer(bf_addr_a))(31 downto 16);
                        bf_b_re <= mem(to_integer(bf_addr_b))(15 downto 0);
                        bf_b_im <= mem(to_integer(bf_addr_b))(31 downto 16);
                        bf_valid_in <= '1';

                        -- Address shift register (4 stages, see type declaration)
                        addr_a_d(0) <= bf_addr_a;
                        addr_a_d(1) <= addr_a_d(0);
                        addr_a_d(2) <= addr_a_d(1);
                        addr_a_d(3) <= addr_a_d(2);
                        addr_b_d(0) <= bf_addr_b;
                        addr_b_d(1) <= addr_b_d(0);
                        addr_b_d(2) <= addr_b_d(1);
                        addr_b_d(3) <= addr_b_d(2);

                        -- Write back once the butterfly result is visible.
                        if bf_valid_out = '1' then
                            mem(to_integer(addr_a_d(3))) <= bf_out_a_im & bf_out_a_re;
                            mem(to_integer(addr_b_d(3))) <= bf_out_b_im & bf_out_b_re;
                        end if;

                        -- Advance indices
                        if bf_idx = to_unsigned(HALF_N - 1, 8) then
                            bf_idx <= (others => '0');
                            if stage = to_unsigned(N_STAGES - 1, 4) then
                                -- Enter DRAIN so the last 4 butterflies of the
                                -- final stage complete their write-back. Jumping
                                -- straight to DONE_PULSE would drop them, since
                                -- the write branch only exists in STAGE_ITER and
                                -- DRAIN.
                                state     <= DRAIN;
                                drain_cnt <= (others => '0');
                            else
                                stage <= stage + 1;
                            end if;
                        else
                            bf_idx <= bf_idx + 1;
                        end if;

                    when DRAIN =>
                        -- Pipeline drain: stop dispatching but keep writing back
                        -- any in-flight butterfly results. The shift register
                        -- keeps advancing so addr_d(3) stays aligned with the
                        -- registered valid_out.
                        bf_valid_in <= '0';
                        addr_a_d(0) <= addr_a_d(0);
                        addr_a_d(1) <= addr_a_d(0);
                        addr_a_d(2) <= addr_a_d(1);
                        addr_a_d(3) <= addr_a_d(2);
                        addr_b_d(0) <= addr_b_d(0);
                        addr_b_d(1) <= addr_b_d(0);
                        addr_b_d(2) <= addr_b_d(1);
                        addr_b_d(3) <= addr_b_d(2);

                        if bf_valid_out = '1' then
                            mem(to_integer(addr_a_d(3))) <= bf_out_a_im & bf_out_a_re;
                            mem(to_integer(addr_b_d(3))) <= bf_out_b_im & bf_out_b_re;
                        end if;

                        if drain_cnt = to_unsigned(5, 3) then
                            state <= DONE_PULSE;
                        else
                            drain_cnt <= drain_cnt + 1;
                        end if;

                    when DONE_PULSE =>
                        bf_valid_in <= '0';
                        done_r      <= '1';
                        busy_r      <= '0';
                        state       <= IDLE;

                end case;
            end if;
        end if;
    end process;

    -- Readout: since bit-reversal was applied on LOAD, the stored result is
    -- already in natural order. Read directly from read_addr.
    process (clk)
    begin
        if rising_edge(clk) then
            read_re <= mem(to_integer(read_addr))(15 downto 0);
            read_im <= mem(to_integer(read_addr))(31 downto 16);
        end if;
    end process;

    ready_in <= '1' when state = LOAD else '0';
    busy     <= busy_r;
    done     <= done_r;

end architecture;
