# =============================================================================
# hw_validate.tcl -- End-to-end SpectraCore-Z7 HW validation via JTAG
# =============================================================================
# When the Zybo Z7-20 is connected:
#   source /opt/Xilinx/2026.1/Vivado/settings64.sh
#   hw_server &                             # background
#   xsdb scripts/hw_validate.tcl
#
# Produces:
#   /tmp/hw_spectrum_bin${TARGET_BIN}.hex  -- dump of the 256 HW FFT bins
#   Reports peak_bin and OK/FAIL verdict against the expected golden.
#
# No PYNQ Linux needed. Initialises PS7 via JTAG and runs 1 FFT with the
# internal signal_generator at bin TARGET_BIN.
# =============================================================================

set BIT_FILE [file normalize [file join [file dirname [info script]] .. build/overlay/spectracore.bit]]
set PS7_INIT_TCL [file normalize [file join [file dirname [info script]] .. build/spectracore.gen/sources_1/bd/spectracore_bd/ip/spectracore_bd_processing_system7_0_0/ps7_init.tcl]]

# Register map (base PS AXI = 0x40000000)
set REG_CTRL      0x40000000
set REG_STATUS    0x40000004
set REG_CONFIG    0x40000008
set REG_FRAME_CNT 0x4000000C
set SPECTRUM_BASE 0x40000400

set N_FFT 256
if {![info exists TARGET_BIN]} { set TARGET_BIN 16 }

puts "========== Connecting JTAG =========="
connect
targets -set -filter {name =~ "xc7z020"}

puts "========== Programming bitstream =========="
if {[catch {fpga -file $BIT_FILE} e]} {
    puts "ERROR fpga: $e"
    disconnect
    exit 1
}
puts "  OK -- $BIT_FILE loaded"

puts "========== Initialising PS7 (clocks + DDR) =========="
targets -set -filter {name =~ "ARM*Cortex-A9*#0"}
after 100
catch {stop}
after 100
source $PS7_INIT_TCL
if {[catch {ps7_init} e]} { puts "ERROR ps7_init: $e"; disconnect; exit 1 }
if {[catch {ps7_post_config} e]} { puts "WARN ps7_post_config: $e" }
after 200
puts "  OK -- PS7 clocks active"

puts "========== Soft reset + signal_gen configuration =========="
mwr -force $REG_CTRL 0x4
after 5
mwr -force $REG_CTRL 0x0
after 5

set phase_inc [expr {int((1 << 32) * $TARGET_BIN / $N_FFT)}]
puts "  phase_inc = 0x[format %x $phase_inc] (bin $TARGET_BIN)"
mwr -force $REG_CONFIG $phase_inc
after 2
mwr -force $REG_CTRL 0x2
after 10  ;# collect_buf fills from sig_gen

puts "========== Launching FFT =========="
mwr -force $REG_CTRL 0x3
after 50
mwr -force $REG_CTRL 0x2
after 10
set status [mrd -force -value $REG_STATUS]
set frames [mrd -force -value $REG_FRAME_CNT]
puts "  STATUS=0x$status  FRAME_CNT=0x$frames"

puts "========== Reading 256 bins =========="
set max_val 0
set peak_bin -1
set fd [open "/tmp/hw_spectrum_bin${TARGET_BIN}.hex" w]
for {set i 0} {$i < $N_FFT} {incr i} {
    set a [expr {$SPECTRUM_BASE + $i*4}]
    set v [mrd -force -value $a]
    set vint [scan $v "%x"]
    puts $fd "$i $v"
    if {$vint > $max_val} { set max_val $vint; set peak_bin $i }
}
close $fd

set expected_pos $TARGET_BIN
set expected_neg [expr {$N_FFT - $TARGET_BIN}]
puts "----------------------------------------"
puts "PEAK_BIN   = $peak_bin"
puts "max_value  = $max_val"
puts "expected   = $expected_pos or $expected_neg"
if {$peak_bin == $expected_pos || $peak_bin == $expected_neg} {
    puts "RESULT     = ✅ VALIDATION OK"
    set ok 0
} else {
    puts "RESULT     = ❌ FAIL (peak at wrong bin)"
    set ok 1
}
puts "Dump       = /tmp/hw_spectrum_bin${TARGET_BIN}.hex"
puts "----------------------------------------"

disconnect
exit $ok
