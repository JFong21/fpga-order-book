# FPGA order book.
#
#   make test                  SystemVerilog testbench, then every cocotb test (Verilator)
#   make tb                    just the SystemVerilog testbench (hw/src/tb/tb_order_book.sv)
#   make dv                    just the cocotb tests (hw/dv), checked against hw/model
#   make dv SEED=7 N_EVENTS=20000
#   make mutate                inject known bugs into the RTL and check the tests catch each one
#   make clean
#
# Needs Verilator 5.020+ and Python with cocotb 1.9.2 (hw/dv/requirements.txt).
# On Windows with Vivado, hw/scripts/run_xsim.ps1 runs the same SystemVerilog testbench in XSim.

RTL := hw/src/rtl/order_book_pkg.sv hw/src/rtl/util/bram_2p.sv hw/src/rtl/best_tracker.sv hw/src/rtl/order_book.sv
TB_DIR := hw/build/tb

test: tb dv

$(TB_DIR)/Vtb_order_book: $(RTL) hw/src/tb/tb_order_book.sv
	@mkdir -p $(TB_DIR)
	verilator --binary --timing -j 0 -Wno-fatal -Wno-lint -Wno-style --top-module tb_order_book \
	  -Mdir $(TB_DIR) $(RTL) hw/src/tb/tb_order_book.sv > $(TB_DIR).log 2>&1 || (tail -30 $(TB_DIR).log; false)

tb: $(TB_DIR)/Vtb_order_book
	cd $(TB_DIR) && ./Vtb_order_book | tee run.log | grep -E "FAIL|Tests:"
	@grep -q "Errors: 0" $(TB_DIR)/run.log

dv:
	$(MAKE) -C hw/dv
	@! grep -q "<failure" hw/dv/results.xml

mutate:
	python3 hw/dv/mutate.py

clean:
	rm -rf hw/build
	$(MAKE) -C hw/dv clean
	rm -rf hw/dv/sim_build hw/dv/results.xml

.PHONY: test tb dv mutate clean
