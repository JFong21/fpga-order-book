`timescale 1ns/1ps
import order_book_pkg::*;

module order_book #(
  parameter PRICE_BITS_P   = PRICE_BITS,
  parameter QTY_BITS_P     = QTY_BITS,
  parameter LEVELS_P       = LEVELS,
  parameter PIPE_CYCLES_P  = PIPE_CYCLES
)(
  input  logic                         clk,
  input  logic                         rst_n,

  // Ingress
  input  logic                         in_valid,
  input  event_t                       in_event,
  output logic                         in_ready,   // keep high for now

  // Egress
  output logic                         out_valid,
  output logic [PRICE_BITS_P-1:0]      best_bid_px,
  output logic [31:0]                  best_bid_qty,
  output logic [PRICE_BITS_P-1:0]      best_ask_px,
  output logic [31:0]                  best_ask_qty
);

  // TODO: replace with BRAM-backed arrays + fixed-latency pipeline
  // Add BRAM for price levels, indexed by PRICE_BITS_P
  // When we get a message with price and quantity we update memory
  // and then propagate the best bid/ask prices and quantities downstream.
  // Placeholders so TB has stable values
  assign in_ready = 1'b1;

  logic [PIPE_CYCLES_P-1:0] vpipe;
  logic bid_we, ask_we;
  logic [PRICE_BITS_P-1:0] bid_px, ask_px;
  logic [QTY_BITS_P-1:0] bid_qty, ask_qty;

  // BRAM instances for bid and ask sides
  bram_2p #(
    .AW($clog2(LEVELS_P)),
    .DW(PRICE_BITS_P + QTY_BITS_P)
  ) bid_bram (
    .clk(clk),
    .a_we(bid_we),
    .a_addr(bid_px),
    .a_wdata(bid_qty),
    .a_rdata(),
    .b_we(1'b0),
    .b_addr(bid_read_addr),
    .b_wdata('0),
    .b_rdata()
  );

  bram_2p #(
    .AW($clog2(LEVELS_P)),
    .DW(PRICE_BITS_P + QTY_BITS_P)
  ) ask_bram (
    .clk(clk),
    .a_we(ask_we),
    .a_addr(ask_px),
    .a_wdata(ask_qty),
    .a_rdata(),
    .b_we(1'b0),
    .b_addr(ask_read_addr),
    .b_wdata('0),
    .b_rdata()
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      vpipe        <= '0;
      out_valid    <= 1'b0;
      best_bid_px  <= '0;
      best_bid_qty <= '0;
      best_ask_px  <= '0;
      best_ask_qty <= '0;
      bid_we       <= 1'b0;
      ask_we       <= 1'b0;
      bid_px       <= '0;
      bid_qty      <= '0;
      ask_px       <= '0;
      ask_qty      <= '0;
    end else begin
      // very temporary: just delay in_valid by PIPE_CYCLES_P
      vpipe     <= {vpipe[PIPE_CYCLES_P-2:0], in_valid};
      out_valid <= vpipe[PIPE_CYCLES_P-1];

      // temp demo behavior: nudge best prices so we see activity
      // TODO: replace with real book logic, add BRAM write and read
      if (in_valid) begin
        if (in_event.side == BID) begin
          best_bid_px  <= in_event.price_idx;
          best_bid_qty <= in_event.qty;
        end else begin
          best_ask_px  <= in_event.price_idx;
          best_ask_qty <= in_event.qty;
        end
      end
    end
  end
endmodule
