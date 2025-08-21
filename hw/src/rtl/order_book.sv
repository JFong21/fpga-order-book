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
  output logic [QTY_BITS-1:0]          best_bid_qty,
  output logic [PRICE_BITS_P-1:0]      best_ask_px,
  output logic [QTY_BITS-1:0]          best_ask_qty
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

  // Declare unused registers
  logic unused_b_we;
  logic [$clog2(LEVELS_P)-1:0] unused_b_addr;
  logic [QTY_BITS_P-1:0] unused_b_wdata;
  logic [QTY_BITS_P-1:0] unused_bid_b_rdata, unused_ask_b_rdata;

  // BRAM instances for bid and ask sides
  bram_2p #(
    .AW($clog2(LEVELS_P)),
    .DW(QTY_BITS_P),
    .DEBUG(1) // Enable debug mode for easier testing
  ) bid_bram (
    .clk(clk),
    .a_we(bid_we),
    .a_addr(bid_px),
    .a_wdata(bid_qty),
    .a_rdata(),
    .b_we(unused_b_we),
    .b_addr(unused_b_addr),
    .b_wdata(unused_b_wdata),
    .b_rdata(unused_bid_b_rdata)
  );

  bram_2p #(
    .AW($clog2(LEVELS_P)),
    .DW(QTY_BITS_P),
    .DEBUG(1) // Enable debug mode for easier testing
  ) ask_bram (
    .clk(clk),
    .a_we(ask_we),
    .a_addr(ask_px),
    .a_wdata(ask_qty),
    .a_rdata(),
    .b_we(unused_b_we),
    .b_addr(unused_b_addr),
    .b_wdata(unused_b_wdata),
    .b_rdata(unused_ask_b_rdata)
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
      bid_we   <= 1'b0; // reset write enables
      ask_we   <= 1'b0;

      // temp demo behavior: nudge best prices so we see activity
      // TODO: replace with real book logic, add BRAM write and read
      // Do this with a statemachine case statement for each message type
      // First get BRAM working for one message type and then move on to others
      if (in_valid) begin
        // Find a way to modify BRAM in 2 cycles, this involves reading the current
        // current quantity at the price level and then writing back
        // the new quantity based on the message type.
        case (in_event.msg_type)
          MSG_ADD: begin // Increase qty at given price
            // For now, just write to BRAM based on side
            if (in_event.side == BID) begin
              bid_we   <= 1'b1;
              bid_px   <= in_event.price_idx;
              bid_qty  <= in_event.qty;
            end else begin
              ask_we   <= 1'b1;
              ask_px   <= in_event.price_idx;
              ask_qty  <= in_event.qty;
            end
          end
          MSG_MOD: begin
            // Modify existing price level, just update quantity
            if (in_event.side == BID) begin
              bid_we   <= 1'b1;
              bid_px   <= in_event.price_idx;
              bid_qty  <= in_event.qty; // modify qty at existing price
            end else begin
              ask_we   <= 1'b1;
              ask_px   <= in_event.price_idx;
              ask_qty  <= in_event.qty; // modify qty at existing price
            end
          end
          MSG_CXL: begin
            // reduce quantity at price level
            bid_we   <= 1'b0;
            ask_we   <= 1'b0;
          end
          MSG_TRD: begin
            // Trade logic, not implemented yet, just ignore for now
            // Removes quantity from best bid/ask
          end
          default: begin // Never expected
            bid_we   <= 1'b0;
            ask_we   <= 1'b0;
          end
        endcase

        // Old logic to set best prices
        // This is just a placeholder, TODO: real logic will read from BRAM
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
