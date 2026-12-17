## =============================================================================
## build.tcl -- Vivado batch synthesis flow for SpectraCore-Z7
## =============================================================================
## Usage:
##   vivado -mode batch -source scripts/build.tcl
##
## Produces:
##   build/spectracore.runs/synth_1/  -- synthesis reports (utilization, timing)
##   build/spectracore.runs/impl_1/   -- implementation reports
##   build/spectracore.runs/impl_1/*.bit  -- bitstream
##
## Target: Zybo Z7-20 (xc7z020clg400-1)
## =============================================================================

set PROJ_NAME "spectracore"
set PROJ_DIR  "build"
set PART      "xc7z020clg400-1"
set BOARD     "digilentinc.com:zybo-z7-20:part0:1.0"

# Clean previous build directory
if {[file exists $PROJ_DIR]} {
    file delete -force $PROJ_DIR
}
file mkdir $PROJ_DIR

# Create project
create_project $PROJ_NAME $PROJ_DIR -part $PART -force

# Try to load the board file (if available)
if {![catch {set_property board_part $BOARD [current_project]}]} {
    puts "INFO: Board file $BOARD loaded."
} else {
    puts "WARN: Board file not available, using only part $PART"
}

# =============================================================================
# Add RTL sources
# =============================================================================
set RTL_FILES [list \
    rtl/hanning_coeffs_pkg.vhd \
    rtl/twiddle_coeffs_pkg.vhd \
    rtl/hanning_window.vhd \
    rtl/twiddle_rom.vhd \
    rtl/signal_generator.vhd \
    rtl/complex_mult.vhd \
    rtl/butterfly.vhd \
    rtl/fft_radix2.vhd \
    rtl/magnitude_sqr.vhd \
    rtl/spectrum_buffer.vhd \
    rtl/axi4lite_ctrl.vhd \
    rtl/spectracore_top.vhd \
]

foreach f $RTL_FILES {
    if {![file exists $f]} {
        puts "ERROR: RTL file not found: $f"
        exit 1
    }
    add_files -norecurse $f
}
set_property FILE_TYPE "VHDL 2008" [get_files *.vhd]

# =============================================================================
# Add constraints
# =============================================================================
add_files -fileset constrs_1 -norecurse constraints/pynq_z7_z20.xdc

# =============================================================================
# Create block design (PS7 + SmartConnect + spectracore_top)
# =============================================================================
source scripts/create_bd.tcl

# Generate the BD wrapper and set it as top
make_wrapper -files [get_files ${PROJ_DIR}/${PROJ_NAME}.srcs/sources_1/bd/spectracore_bd/spectracore_bd.bd] -top
add_files -norecurse ${PROJ_DIR}/${PROJ_NAME}.gen/sources_1/bd/spectracore_bd/hdl/spectracore_bd_wrapper.v

set_property top spectracore_bd_wrapper [current_fileset]
update_compile_order -fileset sources_1

# =============================================================================
# Run synthesis
# =============================================================================
puts "========== Launching synthesis =========="
launch_runs synth_1 -jobs 4
wait_on_run synth_1

if {[get_property PROGRESS [get_runs synth_1]] != "100%"} {
    puts "ERROR: synthesis failed. Check logs."
    exit 1
}

# Utilization report
open_run synth_1 -name synth_1
report_utilization -file ${PROJ_DIR}/post_synth_utilization.rpt
report_timing_summary -file ${PROJ_DIR}/post_synth_timing.rpt
close_design

# =============================================================================
# Run implementation + bitstream
# =============================================================================
puts "========== Launching implementation =========="
launch_runs impl_1 -to_step write_bitstream -jobs 4
wait_on_run impl_1

if {[get_property PROGRESS [get_runs impl_1]] != "100%"} {
    puts "ERROR: implementation failed. Check logs."
    exit 1
}

# Post-impl reports
open_run impl_1
report_utilization -file ${PROJ_DIR}/post_impl_utilization.rpt
report_timing_summary -file ${PROJ_DIR}/post_impl_timing.rpt
report_power -file ${PROJ_DIR}/post_impl_power.rpt

# Export bitstream and HWH (PYNQ overlay)
set BIT_FILE ${PROJ_DIR}/${PROJ_NAME}.runs/impl_1/spectracore_bd_wrapper.bit
set HWH_FILE ${PROJ_DIR}/${PROJ_NAME}.gen/sources_1/bd/spectracore_bd/hw_handoff/spectracore_bd.hwh

if {[file exists $BIT_FILE]} {
    file mkdir ${PROJ_DIR}/overlay
    file copy -force $BIT_FILE ${PROJ_DIR}/overlay/spectracore.bit
    puts "INFO: bitstream copied -> ${PROJ_DIR}/overlay/spectracore.bit"
}
if {[file exists $HWH_FILE]} {
    file copy -force $HWH_FILE ${PROJ_DIR}/overlay/spectracore.hwh
    puts "INFO: hwh copied -> ${PROJ_DIR}/overlay/spectracore.hwh"
}

puts "========== BUILD COMPLETE =========="
exit 0
