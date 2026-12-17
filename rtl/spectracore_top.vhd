-- =============================================================================
-- spectracore_top.vhd — Top integration (signal_gen → window → FFT → mag → BRAM → AXI)
-- =============================================================================
-- Pipeline:
--   [signal_generator or XADC] ─┐
--                               ├─▶ [hanning_window] ─▶ [buffered samples]
--                                                              │
--                                                              ▼
--                                                        [fft_radix2]
--                                                              │
--                                                              ▼
--                                           [bin-by-bin: magnitude_sqr]
--                                                              │
--                                                              ▼
--                                                     [spectrum_buffer]
--                                                              │
--                                                              ▼
--                                                     [axi4lite_ctrl]
--
-- In this version an intermediate buffer accumulates 256 windowed samples,
-- then triggers the FFT, then sequentially reads each FFT bin, applies
-- magnitude_sqr, and writes the result into spectrum_buffer. Less efficient
-- than a fully streaming pipeline but easier to verify. A pipelined version
-- is future work.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity spectracore_top is
    generic (
        AXI_ADDR_WIDTH : integer := 12
    );
    port (
        -- Clock / reset
        clk             : in  std_logic;
        aresetn         : in  std_logic;

        -- Input samples (from XADC or external)
        xadc_sample     : in  signed(15 downto 0);
        xadc_valid      : in  std_logic;

        -- AXI4-Lite slave (control + spectrum read)
        S_AXI_AWADDR    : in  std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);
        S_AXI_AWPROT    : in  std_logic_vector(2 downto 0);
        S_AXI_AWVALID   : in  std_logic;
        S_AXI_AWREADY   : out std_logic;
        S_AXI_WDATA     : in  std_logic_vector(31 downto 0);
        S_AXI_WSTRB     : in  std_logic_vector(3 downto 0);
        S_AXI_WVALID    : in  std_logic;
        S_AXI_WREADY    : out std_logic;
        S_AXI_BRESP     : out std_logic_vector(1 downto 0);
        S_AXI_BVALID    : out std_logic;
        S_AXI_BREADY    : in  std_logic;
        S_AXI_ARADDR    : in  std_logic_vector(AXI_ADDR_WIDTH - 1 downto 0);
        S_AXI_ARPROT    : in  std_logic_vector(2 downto 0);
        S_AXI_ARVALID   : in  std_logic;
        S_AXI_ARREADY   : out std_logic;
        S_AXI_RDATA     : out std_logic_vector(31 downto 0);
        S_AXI_RRESP     : out std_logic_vector(1 downto 0);
        S_AXI_RVALID    : out std_logic;
        S_AXI_RREADY    : in  std_logic
    );
end entity;

architecture rtl of spectracore_top is

    constant N_FFT : integer := 256;

    -- AXI → control regs
    signal start_pulse  : std_logic;
    signal sig_gen_mode : std_logic;
    signal soft_reset   : std_logic;
    signal phase_inc    : unsigned(31 downto 0);
    signal busy         : std_logic := '0';
    signal done_pulse   : std_logic := '0';
    signal frame_count  : unsigned(31 downto 0) := (others => '0');
    signal spec_rd_addr : unsigned(7 downto 0);
    signal spec_rd_data : unsigned(31 downto 0);

    -- signal generator
    signal sg_sample    : signed(15 downto 0);
    signal sg_valid     : std_logic;

    -- input mux (XADC vs signal_gen)
    signal in_sample    : signed(15 downto 0);
    signal in_valid     : std_logic;

    -- hanning window output
    signal win_sample   : signed(15 downto 0);
    signal win_valid    : std_logic;

    -- collection buffer: accumulates 256 windowed samples before triggering FFT
    type buffer_t is array (0 to N_FFT - 1) of signed(15 downto 0);
    signal collect_buf  : buffer_t := (others => (others => '0'));
    signal collect_idx  : unsigned(7 downto 0) := (others => '0');
    signal collect_done : std_logic := '0';

    -- top FSM
    type top_state_t is (S_IDLE, S_COLLECT, S_LOAD_FFT, S_WAIT_FFT, S_READ_FFT, S_DONE);
    signal top_state    : top_state_t := S_IDLE;

    -- FFT interface
    signal fft_start    : std_logic := '0';
    signal fft_valid_in : std_logic := '0';
    signal fft_data_in  : signed(15 downto 0) := (others => '0');
    signal fft_done     : std_logic;
    signal fft_busy     : std_logic;
    signal fft_ready_in : std_logic;
    signal fft_rd_addr  : unsigned(7 downto 0) := (others => '0');
    signal fft_rd_re    : signed(15 downto 0);
    signal fft_rd_im    : signed(15 downto 0);

    -- load/read counters
    signal load_idx     : unsigned(7 downto 0) := (others => '0');
    signal read_idx     : unsigned(7 downto 0) := (others => '0');
    signal read_wait    : unsigned(2 downto 0) := (others => '0');

    -- magnitude pipeline
    signal mag_valid_in : std_logic := '0';
    signal mag_data_re  : signed(15 downto 0) := (others => '0');
    signal mag_data_im  : signed(15 downto 0) := (others => '0');
    signal mag_valid_out: std_logic;
    signal mag_power    : unsigned(31 downto 0);

    -- spectrum buffer writes
    signal spec_wr_en   : std_logic := '0';
    signal spec_wr_addr : unsigned(7 downto 0) := (others => '0');
    signal spec_wr_data : unsigned(31 downto 0) := (others => '0');
    signal mag_wr_idx   : unsigned(7 downto 0) := (others => '0');

    signal rstn_effective : std_logic;

begin

    rstn_effective <= aresetn and (not soft_reset);

    -- input mux: XADC vs internal signal generator
    in_sample <= sg_sample when sig_gen_mode = '1' else xadc_sample;
    in_valid  <= sg_valid  when sig_gen_mode = '1' else xadc_valid;

    ------------------------------------------------------------------
    -- Internal DDS signal generator
    ------------------------------------------------------------------
    u_sig_gen : entity work.signal_generator
        port map (
            clk        => clk,
            rstn       => rstn_effective,
            enable     => '1',
            phase_inc  => phase_inc,
            valid_out  => sg_valid,
            data_out   => sg_sample
        );

    ------------------------------------------------------------------
    -- Streaming Hanning window
    ------------------------------------------------------------------
    u_window : entity work.hanning_window
        port map (
            clk       => clk,
            rstn      => rstn_effective,
            valid_in  => in_valid,
            data_in   => in_sample,
            valid_out => win_valid,
            data_out  => win_sample,
            bin_idx_o => open
        );

    ------------------------------------------------------------------
    -- Top FSM: collects 256 samples, loads FFT, reads bins, computes magnitude
    ------------------------------------------------------------------
    process (clk)
    begin
        if rising_edge(clk) then
            if rstn_effective = '0' then
                top_state     <= S_IDLE;
                collect_idx   <= (others => '0');
                collect_done  <= '0';
                busy          <= '0';
                done_pulse    <= '0';
                frame_count   <= (others => '0');
                fft_start     <= '0';
                fft_valid_in  <= '0';
                fft_data_in   <= (others => '0');
                load_idx      <= (others => '0');
                read_idx      <= (others => '0');
                read_wait     <= (others => '0');
                mag_valid_in  <= '0';
                mag_wr_idx    <= (others => '0');
                spec_wr_en    <= '0';
            else
                -- defaults
                fft_start    <= '0';
                fft_valid_in <= '0';
                mag_valid_in <= '0';
                done_pulse   <= '0';

                -- Collector always active: fills collect_buf while win_valid='1'
                -- until it reaches 256 samples. Frozen once a full frame exists.
                if win_valid = '1' and collect_done = '0' then
                    collect_buf(to_integer(collect_idx)) <= win_sample;
                    if collect_idx = to_unsigned(N_FFT - 1, 8) then
                        collect_done <= '1';
                        collect_idx  <= (others => '0');
                    else
                        collect_idx <= collect_idx + 1;
                    end if;
                end if;

                case top_state is

                    when S_IDLE =>
                        busy <= '0';
                        if start_pulse = '1' and collect_done = '1' then
                            busy      <= '1';
                            fft_start <= '1';
                            load_idx  <= (others => '0');
                            top_state <= S_LOAD_FFT;
                        end if;

                    when S_COLLECT =>
                        -- unused in this version (passive collection in use)
                        top_state <= S_IDLE;

                    when S_LOAD_FFT =>
                        fft_valid_in <= '1';
                        fft_data_in  <= collect_buf(to_integer(load_idx));
                        if load_idx = to_unsigned(N_FFT - 1, 8) then
                            load_idx     <= (others => '0');
                            top_state    <= S_WAIT_FFT;
                        else
                            load_idx <= load_idx + 1;
                        end if;

                    when S_WAIT_FFT =>
                        if fft_done = '1' then
                            read_idx   <= (others => '0');
                            read_wait  <= (others => '0');
                            mag_wr_idx <= (others => '0');
                            top_state  <= S_READ_FFT;
                        end if;

                    when S_READ_FFT =>
                        -- Read bins sequentially. BRAM has 1 cycle latency:
                        -- send addr, wait 1 cycle, then feed magnitude.
                        if read_wait = 0 then
                            -- address issued (driven at the bottom of the arch)
                            read_wait <= read_wait + 1;
                        elsif read_wait = 1 then
                            -- one cycle of BRAM latency
                            read_wait <= read_wait + 1;
                        else
                            -- valid read → forward to magnitude
                            mag_valid_in <= '1';
                            mag_data_re  <= fft_rd_re;
                            mag_data_im  <= fft_rd_im;

                            if read_idx = to_unsigned(N_FFT - 1, 8) then
                                top_state <= S_DONE;
                            else
                                read_idx  <= read_idx + 1;
                                read_wait <= (others => '0');
                            end if;
                        end if;

                    when S_DONE =>
                        -- Wait for the last magnitudes to drain (2-cycle pipe)
                        if mag_wr_idx = to_unsigned(N_FFT - 1, 8) and spec_wr_en = '0' then
                            frame_count  <= frame_count + 1;
                            done_pulse   <= '1';
                            busy         <= '0';
                            collect_done <= '0';
                            top_state    <= S_IDLE;
                        end if;

                end case;

                -- Forward magnitude pipeline output into spectrum_buffer
                spec_wr_en <= mag_valid_out;
                if mag_valid_out = '1' then
                    spec_wr_addr <= mag_wr_idx;
                    spec_wr_data <= mag_power;
                    if mag_wr_idx /= to_unsigned(N_FFT - 1, 8) then
                        mag_wr_idx <= mag_wr_idx + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

    -- FFT read address is driven directly by read_idx during S_READ_FFT
    fft_rd_addr <= read_idx;

    ------------------------------------------------------------------
    -- FFT instance
    ------------------------------------------------------------------
    u_fft : entity work.fft_radix2
        port map (
            clk        => clk,
            rstn       => rstn_effective,
            start      => fft_start,
            done       => fft_done,
            busy       => fft_busy,
            valid_in   => fft_valid_in,
            data_in    => fft_data_in,
            ready_in   => fft_ready_in,
            read_addr  => fft_rd_addr,
            read_re    => fft_rd_re,
            read_im    => fft_rd_im
        );

    ------------------------------------------------------------------
    -- Squared magnitude
    ------------------------------------------------------------------
    u_mag : entity work.magnitude_sqr
        port map (
            clk       => clk,
            valid_in  => mag_valid_in,
            data_re   => mag_data_re,
            data_im   => mag_data_im,
            valid_out => mag_valid_out,
            power_out => mag_power
        );

    ------------------------------------------------------------------
    -- Spectrum buffer
    ------------------------------------------------------------------
    u_spec : entity work.spectrum_buffer
        port map (
            clk     => clk,
            wr_en   => spec_wr_en,
            wr_addr => spec_wr_addr,
            wr_data => spec_wr_data,
            rd_addr => spec_rd_addr,
            rd_data => spec_rd_data
        );

    ------------------------------------------------------------------
    -- AXI4-Lite control
    ------------------------------------------------------------------
    u_axi : entity work.axi4lite_ctrl
        generic map (
            ADDR_WIDTH => AXI_ADDR_WIDTH
        )
        port map (
            S_AXI_ACLK      => clk,
            S_AXI_ARESETN   => aresetn,
            S_AXI_AWADDR    => S_AXI_AWADDR,
            S_AXI_AWPROT    => S_AXI_AWPROT,
            S_AXI_AWVALID   => S_AXI_AWVALID,
            S_AXI_AWREADY   => S_AXI_AWREADY,
            S_AXI_WDATA     => S_AXI_WDATA,
            S_AXI_WSTRB     => S_AXI_WSTRB,
            S_AXI_WVALID    => S_AXI_WVALID,
            S_AXI_WREADY    => S_AXI_WREADY,
            S_AXI_BRESP     => S_AXI_BRESP,
            S_AXI_BVALID    => S_AXI_BVALID,
            S_AXI_BREADY    => S_AXI_BREADY,
            S_AXI_ARADDR    => S_AXI_ARADDR,
            S_AXI_ARPROT    => S_AXI_ARPROT,
            S_AXI_ARVALID   => S_AXI_ARVALID,
            S_AXI_ARREADY   => S_AXI_ARREADY,
            S_AXI_RDATA     => S_AXI_RDATA,
            S_AXI_RRESP     => S_AXI_RRESP,
            S_AXI_RVALID    => S_AXI_RVALID,
            S_AXI_RREADY    => S_AXI_RREADY,
            o_start_pulse   => start_pulse,
            o_sig_gen_mode  => sig_gen_mode,
            o_soft_reset    => soft_reset,
            o_phase_inc     => phase_inc,
            i_busy          => busy,
            i_done_pulse    => done_pulse,
            i_frame_count   => frame_count,
            o_spec_rd_addr  => spec_rd_addr,
            i_spec_rd_data  => spec_rd_data
        );

end architecture;
