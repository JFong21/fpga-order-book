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

run: sim
	$(VVP) $(OUT)

waves:
	open -a gtkwave waves.vcd

clean:
	rm -f $(OUT) waves.vcd *.vcd *.log
