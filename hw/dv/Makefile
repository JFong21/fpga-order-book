# cocotb tests for order_book under Verilator.
#   make -C hw/dv                  all tests
#   make -C hw/dv SEED=7 N_EVENTS=20000
#   make -C hw/dv TESTCASE=lost_best_under_load
SIM ?= verilator
TOPLEVEL_LANG = verilog
TOPLEVEL = order_book
MODULE = test_order_book
RTL = $(abspath ../src/rtl)
VERILOG_SOURCES = $(RTL)/order_book_pkg.sv $(RTL)/util/bram_2p.sv $(RTL)/best_tracker.sv $(RTL)/order_book.sv
EXTRA_ARGS += -Wno-fatal -Wno-lint -Wno-style
export SEED ?= 1
export N_EVENTS ?= 4000
include $(shell cocotb-config --makefiles)/Makefile.sim
