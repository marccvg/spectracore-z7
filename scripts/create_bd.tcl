## =============================================================================
## create_bd.tcl -- Block Design: PS7 + SmartConnect + spectracore_top
## =============================================================================
## Creates the BD "spectracore_bd" with:
##   - processing_system7_0  (ARM Zynq)
##   - smartconnect_0        (AXI interconnect, 1 master -> 1 slave)
##   - rst_ps7_0_fclk0       (reset synchronizer)
##   - spectracore_top       (custom RTL)
##
## AXI mapping:
##   0x4000_0000 -- 0x4000_0FFF  -> spectracore_top S_AXI (4 KB)
## =============================================================================

set BD_NAME "spectracore_bd"

create_bd_design $BD_NAME

# -----------------------------------------------------------------------------
# PS7 (ARM Cortex-A9)
# -----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7 processing_system7_0

# Apply the board preset (Zybo Z7-20) if available
if {![catch {apply_bd_automation -rule xilinx.com:bd_rule:processing_system7 \
    -config {make_external "FIXED_IO, DDR" apply_board_preset "1" Master "Disable" Slave "Disable"} \
    [get_bd_cells processing_system7_0]}]} {
    puts "INFO: board preset applied"
}

# Set FCLK_CLK0 to 100 MHz and enable 1 AXI GP master
set_property -dict [list \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {100} \
    CONFIG.PCW_USE_M_AXI_GP0 {1} \
    CONFIG.PCW_USE_S_AXI_HP0 {0} \
] [get_bd_cells processing_system7_0]

# -----------------------------------------------------------------------------
# Reset synchronizer
# -----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_ps7_0_fclk0

# -----------------------------------------------------------------------------
# AXI SmartConnect (1 master -> 1 slave, can be extended)
# -----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect smartconnect_0
set_property -dict [list \
    CONFIG.NUM_SI {1} \
    CONFIG.NUM_MI {1} \
] [get_bd_cells smartconnect_0]

# -----------------------------------------------------------------------------
# spectracore_top (custom RTL)
# -----------------------------------------------------------------------------
create_bd_cell -type module -reference spectracore_top spectracore_top_0

# -----------------------------------------------------------------------------
# External ports (LEDs + XADC placeholder)
# -----------------------------------------------------------------------------
create_bd_port -dir O -from 3 -to 0 led

# XADC sample: tied to 0 for now (a real version would connect an XADC IP).
# In this iteration the internal signal_generator is the main source.

# Connect LEDs (visible status).
# We could add combinational logic via Vector Logic here, but for simplicity
# we will wire busy and done_pulse directly in the VHDL wrapper in future
# versions. For now: LEDs tied to 0 (minimal signal).
# Minimal workaround: a constant block with value 0.
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant xlconstant_leds
set_property -dict [list \
    CONFIG.CONST_WIDTH {4} \
    CONFIG.CONST_VAL {0} \
] [get_bd_cells xlconstant_leds]
connect_bd_net [get_bd_pins xlconstant_leds/dout] [get_bd_ports led]

# XADC placeholder: constant 0 (16 bits)
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant xlconstant_xadc
set_property -dict [list \
    CONFIG.CONST_WIDTH {16} \
    CONFIG.CONST_VAL {0} \
] [get_bd_cells xlconstant_xadc]

create_bd_cell -type ip -vlnv xilinx.com:ip:xlconstant xlconstant_zero
set_property -dict [list \
    CONFIG.CONST_WIDTH {1} \
    CONFIG.CONST_VAL {0} \
] [get_bd_cells xlconstant_zero]

connect_bd_net [get_bd_pins xlconstant_xadc/dout] [get_bd_pins spectracore_top_0/xadc_sample]
connect_bd_net [get_bd_pins xlconstant_zero/dout] [get_bd_pins spectracore_top_0/xadc_valid]

# -----------------------------------------------------------------------------
# Connect clocks and resets
# -----------------------------------------------------------------------------
connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
               [get_bd_pins rst_ps7_0_fclk0/slowest_sync_clk]
connect_bd_net [get_bd_pins processing_system7_0/FCLK_RESET0_N] \
               [get_bd_pins rst_ps7_0_fclk0/ext_reset_in]

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
               [get_bd_pins processing_system7_0/M_AXI_GP0_ACLK]

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
               [get_bd_pins smartconnect_0/aclk]
connect_bd_net [get_bd_pins rst_ps7_0_fclk0/peripheral_aresetn] \
               [get_bd_pins smartconnect_0/aresetn]

connect_bd_net [get_bd_pins processing_system7_0/FCLK_CLK0] \
               [get_bd_pins spectracore_top_0/clk]
connect_bd_net [get_bd_pins rst_ps7_0_fclk0/peripheral_aresetn] \
               [get_bd_pins spectracore_top_0/aresetn]

# -----------------------------------------------------------------------------
# Connect AXI
# -----------------------------------------------------------------------------
connect_bd_intf_net [get_bd_intf_pins processing_system7_0/M_AXI_GP0] \
                    [get_bd_intf_pins smartconnect_0/S00_AXI]
connect_bd_intf_net [get_bd_intf_pins smartconnect_0/M00_AXI] \
                    [get_bd_intf_pins spectracore_top_0/S_AXI]

# -----------------------------------------------------------------------------
# Address mapping
# -----------------------------------------------------------------------------
assign_bd_address -target_address_space /processing_system7_0/Data \
                  [get_bd_addr_segs spectracore_top_0/S_AXI/reg0] \
                  -force
set_property offset 0x40000000 \
    [get_bd_addr_segs processing_system7_0/Data/SEG_spectracore_top_0_reg0]
set_property range 4K \
    [get_bd_addr_segs processing_system7_0/Data/SEG_spectracore_top_0_reg0]

# Validate and save
validate_bd_design
save_bd_design

puts "INFO: Block design $BD_NAME created and validated."
