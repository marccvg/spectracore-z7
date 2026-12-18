# Cocotb Makefile -- SpectraCore-Z7 testbenches
#
# Usage:
#   make MODULE=test_hanning       -> run test_hanning.py
#   make MODULE=test_twiddle       -> run test_twiddle.py
#   make MODULE=test_signal_gen    -> run test_signal_gen.py
#   make MODULE=test_butterfly     -> run test_butterfly.py
#   make MODULE=test_fft           -> run test_fft.py
#   make MODULE=test_magnitude     -> run test_magnitude.py
#   make MODULE=test_axi4lite      -> run test_axi4lite.py
#   make sim MODULE=test_fft        -> explicit single-test target (recommended)
#   make test-all                   -> run all testbenches (was 'all'; renamed to avoid
#                                      infinite recursion with cocotb Makefile.sim)
#   make clean                      -> clean build artifacts
#
# Requirements:
#   pip install cocotb numpy
#   apt install ghdl   (or any cocotb-compatible simulator)

SIM ?= ghdl
TOPLEVEL_LANG ?= vhdl
VHDL_STANDARD ?= 08

RTL_DIR = $(abspath ../../rtl)
MODULE ?= test_hanning

# Waveform dump: set WAVES=1 to produce wave.ghw in this directory.
# Open with:  gtkwave wave.ghw layout.gtkw
WAVES ?= 0
ifeq ($(WAVES),1)
    SIM_ARGS += --wave=wave.ghw
endif

ifeq ($(MODULE),test_hanning)
    VHDL_SOURCES = $(RTL_DIR)/hanning_coeffs_pkg.vhd $(RTL_DIR)/hanning_window.vhd
    TOPLEVEL = hanning_window
else ifeq ($(MODULE),test_twiddle)
    VHDL_SOURCES = $(RTL_DIR)/twiddle_coeffs_pkg.vhd $(RTL_DIR)/twiddle_rom.vhd
    TOPLEVEL = twiddle_rom
else ifeq ($(MODULE),test_signal_gen)
    VHDL_SOURCES = $(RTL_DIR)/signal_generator.vhd
    TOPLEVEL = signal_generator
else ifeq ($(MODULE),test_butterfly)
    VHDL_SOURCES = $(RTL_DIR)/complex_mult.vhd $(RTL_DIR)/butterfly.vhd
    TOPLEVEL = butterfly
else ifeq ($(MODULE),test_fft)
    VHDL_SOURCES = \
        $(RTL_DIR)/twiddle_coeffs_pkg.vhd \
        $(RTL_DIR)/twiddle_rom.vhd \
        $(RTL_DIR)/complex_mult.vhd \
        $(RTL_DIR)/butterfly.vhd \
        $(RTL_DIR)/fft_radix2.vhd
    TOPLEVEL = fft_radix2
else ifeq ($(MODULE),test_magnitude)
    VHDL_SOURCES = $(RTL_DIR)/magnitude_sqr.vhd
    TOPLEVEL = magnitude_sqr
else ifeq ($(MODULE),test_axi4lite)
    VHDL_SOURCES = $(RTL_DIR)/axi4lite_ctrl.vhd
    TOPLEVEL = axi4lite_ctrl
else ifeq ($(MODULE),test_spectracore_top)
    VHDL_SOURCES = \
        $(RTL_DIR)/hanning_coeffs_pkg.vhd \
        $(RTL_DIR)/twiddle_coeffs_pkg.vhd \
        $(RTL_DIR)/hanning_window.vhd \
        $(RTL_DIR)/twiddle_rom.vhd \
        $(RTL_DIR)/signal_generator.vhd \
        $(RTL_DIR)/complex_mult.vhd \
        $(RTL_DIR)/butterfly.vhd \
        $(RTL_DIR)/fft_radix2.vhd \
        $(RTL_DIR)/magnitude_sqr.vhd \
        $(RTL_DIR)/spectrum_buffer.vhd \
        $(RTL_DIR)/axi4lite_ctrl.vhd \
        $(RTL_DIR)/spectracore_top.vhd
    TOPLEVEL = spectracore_top
endif

export MODULE
export TOPLEVEL
export TOPLEVEL_LANG
export VHDL_SOURCES

include $(shell cocotb-config --makefiles)/Makefile.sim

test-all:
	$(MAKE) sim MODULE=test_hanning
	$(MAKE) sim MODULE=test_twiddle
	$(MAKE) sim MODULE=test_signal_gen
	$(MAKE) sim MODULE=test_butterfly
	$(MAKE) sim MODULE=test_fft
	$(MAKE) sim MODULE=test_magnitude
	$(MAKE) sim MODULE=test_axi4lite

.PHONY: test-all clean
