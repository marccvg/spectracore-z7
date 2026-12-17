-- =============================================================================
-- axi4lite_ctrl.vhd — AXI4-Lite slave + register bank + spectrum access
-- =============================================================================
-- Register map (byte address, word-aligned):
--
--   0x0000  CTRL         [RW]  bit[0] = start_pulse   write triggers a 1-cycle start
--                              bit[1] = sig_gen_mode  0=XADC input, 1=internal DDS
--                              bit[2] = soft_reset    internal reset pulse
--   0x0004  STATUS       [RO]  bit[0] = busy
--                              bit[1] = last_done     '1' after done, cleared on read
--                              bit[15:8] = frame_count[7:0]
--   0x0008  CONFIG       [RW]  bits[31:0] = signal_generator phase_inc
--   0x000C  FRAME_CNT    [RO]  bits[31:0] = completed FFT counter
--
--   0x0400 - 0x07FC  SPECTRUM BINS [RO]
--     256 words of 32-bit, mapping power[0..255]
--
-- Spectrum lives at offset 0x400 (addr[10]=1) to leave room for future control
-- registers.
-- =============================================================================

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity axi4lite_ctrl is
    generic (
        ADDR_WIDTH : integer := 12  -- 4 KB address space (2^12 bytes)
    );
    port (
        -- Clock / Reset
        S_AXI_ACLK     : in  std_logic;
        S_AXI_ARESETN  : in  std_logic;

        -- AXI Write Address
        S_AXI_AWADDR   : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        S_AXI_AWPROT   : in  std_logic_vector(2 downto 0);
        S_AXI_AWVALID  : in  std_logic;
        S_AXI_AWREADY  : out std_logic;

        -- AXI Write Data
        S_AXI_WDATA    : in  std_logic_vector(31 downto 0);
        S_AXI_WSTRB    : in  std_logic_vector(3 downto 0);
        S_AXI_WVALID   : in  std_logic;
        S_AXI_WREADY   : out std_logic;

        -- AXI Write Response
        S_AXI_BRESP    : out std_logic_vector(1 downto 0);
        S_AXI_BVALID   : out std_logic;
        S_AXI_BREADY   : in  std_logic;

        -- AXI Read Address
        S_AXI_ARADDR   : in  std_logic_vector(ADDR_WIDTH - 1 downto 0);
        S_AXI_ARPROT   : in  std_logic_vector(2 downto 0);
        S_AXI_ARVALID  : in  std_logic;
        S_AXI_ARREADY  : out std_logic;

        -- AXI Read Data
        S_AXI_RDATA    : out std_logic_vector(31 downto 0);
        S_AXI_RRESP    : out std_logic_vector(1 downto 0);
        S_AXI_RVALID   : out std_logic;
        S_AXI_RREADY   : in  std_logic;

        -- user-side signals (toward the rest of the design)
        o_start_pulse   : out std_logic;
        o_sig_gen_mode  : out std_logic;
        o_soft_reset    : out std_logic;
        o_phase_inc     : out unsigned(31 downto 0);

        i_busy          : in  std_logic;
        i_done_pulse    : in  std_logic;
        i_frame_count   : in  unsigned(31 downto 0);

        -- Spectrum buffer read port
        o_spec_rd_addr  : out unsigned(7 downto 0);
        i_spec_rd_data  : in  unsigned(31 downto 0)
    );
end entity;

architecture rtl of axi4lite_ctrl is

    -- Register addresses (word-aligned, bits [11:2])
    constant ADDR_CTRL      : unsigned(9 downto 0) := "0000000000";  -- 0x000 >> 2
    constant ADDR_STATUS    : unsigned(9 downto 0) := "0000000001";  -- 0x004 >> 2
    constant ADDR_CONFIG    : unsigned(9 downto 0) := "0000000010";  -- 0x008 >> 2
    constant ADDR_FRAME_CNT : unsigned(9 downto 0) := "0000000011";  -- 0x00C >> 2
    -- Spectrum range: 0x400..0x7FC → word addr 0x100..0x1FF
    constant SPECTRUM_BASE  : unsigned(9 downto 0) := "0100000000";  -- 0x400 >> 2

    -- internal registers
    signal ctrl_reg      : std_logic_vector(31 downto 0) := (others => '0');
    signal config_reg    : std_logic_vector(31 downto 0) := (others => '0');
    signal last_done     : std_logic := '0';
    signal start_pulse_r : std_logic := '0';

    -- Write FSM
    type wr_state_t is (W_IDLE, W_PROCESS, W_RESP);
    signal wr_state   : wr_state_t := W_IDLE;
    signal awaddr_lat : std_logic_vector(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal wdata_lat  : std_logic_vector(31 downto 0) := (others => '0');
    signal awready_r  : std_logic := '0';
    signal wready_r   : std_logic := '0';
    signal bvalid_r   : std_logic := '0';
    signal bresp_r    : std_logic_vector(1 downto 0) := "00";

    -- Read FSM
    type rd_state_t is (R_IDLE, R_READ, R_SPEC_WAIT, R_RESP);
    signal rd_state   : rd_state_t := R_IDLE;
    signal araddr_lat : std_logic_vector(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal arready_r  : std_logic := '0';
    signal rvalid_r   : std_logic := '0';
    signal rdata_r    : std_logic_vector(31 downto 0) := (others => '0');
    signal rresp_r    : std_logic_vector(1 downto 0) := "00";
    signal rd_is_spec : std_logic := '0';

begin

    S_AXI_AWREADY <= awready_r;
    S_AXI_WREADY  <= wready_r;
    S_AXI_BVALID  <= bvalid_r;
    S_AXI_BRESP   <= bresp_r;
    S_AXI_ARREADY <= arready_r;
    S_AXI_RVALID  <= rvalid_r;
    S_AXI_RDATA   <= rdata_r;
    S_AXI_RRESP   <= rresp_r;

    -- User signals
    o_start_pulse  <= start_pulse_r;
    o_sig_gen_mode <= ctrl_reg(1);
    o_soft_reset   <= ctrl_reg(2);
    o_phase_inc    <= unsigned(config_reg);

    -- "last_done" bit: set on done_pulse, cleared when the host reads STATUS.
    process (S_AXI_ACLK)
    begin
        if rising_edge(S_AXI_ACLK) then
            if S_AXI_ARESETN = '0' then
                last_done <= '0';
            else
                if i_done_pulse = '1' then
                    last_done <= '1';
                elsif (rd_state = R_RESP) and
                      (araddr_lat(ADDR_WIDTH - 1 downto 2) = std_logic_vector(ADDR_STATUS)) and
                      (S_AXI_RREADY = '1') then
                    -- clear-on-read of STATUS
                    last_done <= '0';
                end if;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- WRITE channel FSM
    ------------------------------------------------------------------
    process (S_AXI_ACLK)
        variable waddr_idx : unsigned(9 downto 0);
    begin
        if rising_edge(S_AXI_ACLK) then
            if S_AXI_ARESETN = '0' then
                wr_state      <= W_IDLE;
                awready_r     <= '0';
                wready_r      <= '0';
                bvalid_r      <= '0';
                bresp_r       <= "00";
                start_pulse_r <= '0';
                ctrl_reg      <= (others => '0');
                config_reg    <= (others => '0');
                awaddr_lat    <= (others => '0');
                wdata_lat     <= (others => '0');
            else
                start_pulse_r <= '0';  -- 1-cycle pulse default

                case wr_state is

                    when W_IDLE =>
                        awready_r <= '1';
                        wready_r  <= '1';
                        if S_AXI_AWVALID = '1' and S_AXI_WVALID = '1' then
                            awaddr_lat <= S_AXI_AWADDR;
                            wdata_lat  <= S_AXI_WDATA;
                            awready_r  <= '0';
                            wready_r   <= '0';
                            wr_state   <= W_PROCESS;
                        end if;

                    when W_PROCESS =>
                        waddr_idx := unsigned(awaddr_lat(ADDR_WIDTH - 1 downto 2));
                        bresp_r <= "00";  -- OKAY default

                        if waddr_idx = ADDR_CTRL then
                            ctrl_reg      <= wdata_lat;
                            if wdata_lat(0) = '1' then
                                start_pulse_r <= '1';
                            end if;
                        elsif waddr_idx = ADDR_CONFIG then
                            config_reg <= wdata_lat;
                        else
                            -- write to a non-writable address → SLVERR
                            bresp_r <= "10";
                        end if;

                        bvalid_r <= '1';
                        wr_state <= W_RESP;

                    when W_RESP =>
                        if S_AXI_BREADY = '1' and bvalid_r = '1' then
                            bvalid_r <= '0';
                            wr_state <= W_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

    ------------------------------------------------------------------
    -- READ channel FSM
    ------------------------------------------------------------------
    process (S_AXI_ACLK)
        variable raddr_idx : unsigned(9 downto 0);
        variable is_spec   : boolean;
    begin
        if rising_edge(S_AXI_ACLK) then
            if S_AXI_ARESETN = '0' then
                rd_state   <= R_IDLE;
                arready_r  <= '0';
                rvalid_r   <= '0';
                rdata_r    <= (others => '0');
                rresp_r    <= "00";
                araddr_lat <= (others => '0');
                rd_is_spec <= '0';
            else

                case rd_state is

                    when R_IDLE =>
                        arready_r <= '1';
                        if S_AXI_ARVALID = '1' then
                            araddr_lat <= S_AXI_ARADDR;
                            arready_r  <= '0';
                            rd_state   <= R_READ;
                        end if;

                    when R_READ =>
                        raddr_idx := unsigned(araddr_lat(ADDR_WIDTH - 1 downto 2));
                        rresp_r   <= "00";
                        is_spec   := (raddr_idx(9 downto 8) = "01");
                        rd_is_spec <= '0';

                        if raddr_idx = ADDR_CTRL then
                            rdata_r <= ctrl_reg;
                        elsif raddr_idx = ADDR_STATUS then
                            rdata_r <= (others => '0');
                            rdata_r(0) <= i_busy;
                            rdata_r(1) <= last_done;
                            rdata_r(15 downto 8) <= std_logic_vector(i_frame_count(7 downto 0));
                        elsif raddr_idx = ADDR_CONFIG then
                            rdata_r <= config_reg;
                        elsif raddr_idx = ADDR_FRAME_CNT then
                            rdata_r <= std_logic_vector(i_frame_count);
                        elsif is_spec then
                            -- Spectrum: set the address for spec_buf. The BRAM
                            -- is registered (1-cycle latency), so we go through
                            -- R_SPEC_WAIT before capturing the data; otherwise
                            -- we would read mem[addr_PREVIOUS].
                            rd_is_spec <= '1';
                            o_spec_rd_addr <= raddr_idx(7 downto 0);
                        else
                            -- invalid address
                            rdata_r <= (others => '0');
                            rresp_r <= "10";  -- SLVERR
                        end if;

                        -- Next state uses the combinational `is_spec` variable
                        -- (not the signal rd_is_spec, which still holds the
                        -- pre-edge value and would be '0' when coming from
                        -- R_IDLE).
                        if is_spec then
                            -- one extra cycle to let the registered BRAM output settle
                            rd_state <= R_SPEC_WAIT;
                        else
                            rvalid_r <= '1';
                            rd_state <= R_RESP;
                        end if;

                    when R_SPEC_WAIT =>
                        -- wait cycle: spec_buf captured rd_addr in R_READ,
                        -- its rd_data_r is written this cycle and visible in
                        -- R_RESP next cycle.
                        rd_state <= R_RESP;

                    when R_RESP =>
                        if rd_is_spec = '1' and rvalid_r = '0' then
                            -- latch BRAM data (ready after R_SPEC_WAIT) and assert valid
                            rdata_r  <= std_logic_vector(i_spec_rd_data);
                            rvalid_r <= '1';
                        elsif S_AXI_RREADY = '1' and rvalid_r = '1' then
                            rvalid_r   <= '0';
                            rd_is_spec <= '0';
                            rd_state   <= R_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

    -- Spectrum read address is driven inside the R_READ branch above.

end architecture;
