IVERILOG ?= iverilog
VVP      ?= vvp
TOPTB    ?= tb_order_book
OUT      ?= sim.out

RTL_SRCS = \
  ../src/rtl/order_book_pkg.sv \
  ../src/rtl/util/bram_2p.sv \
  ../src/rtl/order_book.sv

TB_SRCS  = \
  ../src/tb/tb_order_book.sv

all: run

sim:
	$(IVERILOG) -g2012 -o $(OUT) $(RTL_SRCS) $(TB_SRCS)

sim_debug:
	$(IVERILOG) -g2012 -DDEBUG -o $(OUT) $(RTL_SRCS) $(TB_SRCS)

run: sim
	$(VVP) $(OUT)

run_debug: sim_debug
	$(VVP) $(OUT)

waves:
	gtkwave -a ../sim/waves/order_book.gtkw waves.vcd &

clean:
	rm -f $(OUT) waves.vcd *.vcd *.log
