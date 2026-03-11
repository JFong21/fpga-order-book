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

  // Accept all incoming events
  assign in_ready = 1'b1;

  logic [PIPE_CYCLES_P-1:0] vpipe;
  logic bid_we, ask_we;
  logic [PRICE_BITS_P-1:0] bid_px, ask_px;
  logic [QTY_BITS_P-1:0] bid_qty, ask_qty;

  // READ data from Port A
  logic [QTY_BITS_P-1:0] bid_a_rdata, ask_a_rdata;

  // WRITE side (Port B)
  logic                  bid_b_we, ask_b_we;
  logic [$clog2(LEVELS_P)-1:0] bid_b_addr, ask_b_addr;
  logic [QTY_BITS_P-1:0]       bid_b_wdata, ask_b_wdata;

  // Pipline stages for BRAM read/write
  event_t s0_event, s1_event;
  logic [QTY_BITS_P-1:0] s1_old_qty;    // BRAM read (or forwarded) value
  logic [QTY_BITS_P-1:0] s2_new_qty;
  logic [PRICE_BITS_P-1:0] s2_addr;
  logic s2_side;

  // forwarding history
  logic last_valid, last_side;
  logic [PRICE_BITS_P-1:0] last_addr;
  logic [QTY_BITS_P-1:0]   last_new_qty;





  // BRAM instances for bid and ask sides
bram_2p #(
  .AW($clog2(LEVELS_P)), .DW(QTY_BITS_P)
) bid_bram (
  .clk    (clk),
  // Port A = READ
  .a_we   (1'b0),
  .a_addr (/* S1 read addr */ bid_px),
  .a_wdata('0),
  .a_rdata(bid_a_rdata),
  // Port B = WRITE
  .b_we   (bid_b_we),
  .b_addr (bid_b_addr),
  .b_wdata(bid_b_wdata),
  .b_rdata() // unused
);

bram_2p #(
  .AW($clog2(LEVELS_P)), .DW(QTY_BITS_P)
) ask_bram (
  .clk    (clk),
  .a_we   (1'b0),
  .a_addr (ask_px),
  .a_wdata('0),
  .a_rdata(ask_a_rdata),
  .b_we   (ask_b_we),
  .b_addr (ask_b_addr),
  .b_wdata(ask_b_wdata),
  .b_rdata()
);

// Use true dual-port BRAM per side (bid and ask). Assign:
// Port A = read for the current event (stage S1).
// Port B = write for the previous event’s result (stage S2).

// Pipeline:
// S0 (accept): latch the incoming event (msg_type/side/price/qty).
// S1 (read): present price to Port A, get old_qty (registered BRAM output).
// S2 (modify+write): compute new_qty = f(old_qty, msg), clamp, and write via Port B to the same address captured for that event. Update best/bitmap and emit outputs.
// In the same clock S2 writes result for event k, S1 is reading for event k+1, and S0 accepts event k+2. That’s how you sustain 1/cycle.


generate if (PIPE_CYCLES_P == 2) begin: g_dog
    initial $error("Currently only LEVELS_P=2^PRICE_BITS_P is supported");
  end

  // S0: latch input and advance valid pipe
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_evt <= '0;
      vpipe  <= '0;
    end else begin
      if (in_valid) s0_evt <= in_event;
      vpipe <= {vpipe[PIPE_CYCLES_P-2:0], in_valid};
    end
  end

  // S1: present addr to BRAM-A, capture old qty next cycle
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s1_evt     <= '0;
      bid_px     <= '0;
      ask_px     <= '0;
      s1_old_qty <= '0;
    end else begin
      // advance event
      s1_evt <= s0_evt;

      // drive READ addr on the chosen side
      if (s0_evt.side == BID) begin
        bid_px <= s0_evt.price_idx;
      end else begin
        ask_px <= s0_evt.price_idx;
      end

      // forwarding: if previous write hit same (side, addr), use last_new_qty
      if (last_valid && (s0_evt.side == last_side) && (s0_evt.price_idx == last_addr)) begin
        s1_old_qty <= last_new_qty;
      end else begin
        s1_old_qty <= (s0_evt.side==BID) ? bid_a_rdata : ask_a_rdata;
      end
    end
  end

  function automatic [QTY_BITS_P-1:0] clamp0(input signed [QTY_BITS_P:0] x);
  return (x < 0) ? '0 : x[QTY_BITS_P-1:0];
  endfunction


  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      // clears
      bid_b_we   <= 1'b0;
      ask_b_we   <= 1'b0;
      last_valid <= 1'b0;
      out_valid  <= 1'b0;
    end else begin
      // defaults
      bid_b_we  <= 1'b0;
      ask_b_we  <= 1'b0;

      // arithmetic
      automatic logic signed [QTY_BITS_P:0] tmp;
      unique case (s1_evt.msg_type)
        MSG_ADD: tmp = $signed({1'b0,s1_old_qty}) + $signed({1'b0,s1_evt.qty});
        // For MOD, treat s1_evt.qty as signed delta; ensure your generator sends 2's complement.
        MSG_MOD: tmp = $signed({1'b0,s1_old_qty}) + $signed(s1_evt.qty);
        MSG_CXL: tmp = $signed({1'b0,s1_old_qty}) - $signed({1'b0,s1_evt.qty});
        MSG_TRD: tmp = $signed({1'b0,s1_old_qty}) - $signed({1'b0,s1_evt.qty});
        default: tmp = $signed({1'b0,s1_old_qty});
      endcase
      s2_new_qty <= clamp0(tmp);
      s2_addr    <= s1_evt.price_idx;
      s2_side    <= s1_evt.side;

      // WRITE on Port B to the chosen side
      if (s1_evt.side == BID) begin
        bid_b_we    <= 1'b1;
        bid_b_addr  <= s1_evt.price_idx;
        bid_b_wdata <= s2_new_qty;
      end else begin
        ask_b_we    <= 1'b1;
        ask_b_addr  <= s1_evt.price_idx;
        ask_b_wdata <= s2_new_qty;
      end

      // record for forwarding
      last_valid   <= 1'b1;
      last_side    <= s1_evt.side;
      last_addr    <= s1_evt.price_idx;
      last_new_qty <= s2_new_qty;

      // fixed-latency valid: exactly PIPE_CYCLES behind in_valid
      out_valid <= vpipe[PIPE_CYCLES_P-1];
    end
  end
endgenerate




generate if (PIPE_CYCLES_P == 3) begin: g_lotr
  initial $error("Currently only PIPE_CYCLES_P=3 is supported");
end

// Pipeline stage S0 to latch event
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_event <= '0;
      s1_event <= '0;
      s1_price_idx <= '0;
      s1_qty <= '0;
    end else begin
      // Stage S0: latch incoming event
      if (in_valid) begin
        s0_event <= in_event;
      end

      // Stage S1: move event to next stage and read BRAM
      s1_event <= s0_event;
      s1_price_idx <= s0_event.price_idx;
      s1_qty <= (s0_event.side == BID) ? unused_bid_b_rdata : unused_ask_b_rdata; // Read from appropriate BRAM

    end
  end

  // Port B: WRITE
  function automatic [QTY_BITS_P-1:0] clamp0(input signed [QTY_BITS_P:0] x);
    return (x < 0) ? '0 : x[QTY_BITS_P-1:0];
  endfunction

// Pipline stage S1 to S2: compute new quantity and prepare write
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      out_valid   <= 1'b0;
      s2_we       <= 1'b0;
      last_valid  <= 1'b0;
    end else begin
      // default
      s2_we <= 1'b0;

      // compute new qty based on msg
      automatic logic signed [QTY_BITS_P:0] tmp;
      unique case (s1_evt.msg)
        MSG_ADD: tmp = $signed({1'b0,s1_old_qty}) + $signed({1'b0,s1_evt.qty});
        MSG_MOD: tmp = $signed({1'b0,s1_old_qty}) + $signed(s1_evt.qty);  // qty treated as signed delta
        MSG_CXL: tmp = $signed({1'b0,s1_old_qty}) - $signed({1'b0,s1_evt.qty});
        MSG_TRD: tmp = $signed({1'b0,s1_old_qty}) - $signed({1'b0,s1_evt.qty}); // hit resting side
        default: tmp = $signed({1'b0,s1_old_qty});
      endcase
      s2_new_qty <= clamp0(tmp);
      // write back
      s2_addr    <= s1_evt.px;
      s2_we      <= 1'b1;

      // actual BRAM write
      if (s1_evt.side==BID) begin
        bid_b_we    <= 1'b1;
        bid_b_addr  <= s1_evt.px;
        bid_b_wdata <= s2_new_qty;
      end else begin
        ask_b_we    <= 1'b1;
        ask_b_addr  <= s1_evt.px;
        ask_b_wdata <= s2_new_qty;
      end

      // record last write for forwarding
      last_valid <= 1'b1;
      last_side  <= s1_evt.side;
      last_addr  <= s1_evt.px;
      last_new_qty <= s2_new_qty;

      // // update bitmap + best based on s2_new_qty
      // if (s1_evt.side==BID) begin
      //   bid_bitmap[s1_evt.px] <= (s2_new_qty != '0);
      //   if (s1_evt.px >= best_bid_px) begin
      //     if (s2_new_qty != '0) begin
      //       best_bid_px  <= s1_evt.px;
      //       best_bid_qty <= s2_new_qty;
      //     end
      //     else begin
      //       // current best might have gone to zero → find next lower 1 in bitmap
      //       // simple bounded scan to start; upgrade to priority-encode later
      //       automatic int i;
      //       for (i = best_bid_px; i >= 0; i--) if (bid_bitmap[i]) begin
      //         best_bid_px  <= i[PRICE_BITS_P-1:0];
      //         best_bid_qty <= /* you may read ask/bid BRAM B in parallel, or maintain a mirror small RAM of top levels */;
      //         break;
      //       end
      //     end
      //   end
      //   // else if s1_evt.px < best_bid_px and we reduced qty at best level, handle similarly…
      // end else begin
      //   ask_bitmap[s1_evt.px] <= (s2_new_qty != '0);
      //   if (s1_evt.px <= best_ask_px) begin
      //     if (s2_new_qty != '0) begin
      //       best_ask_px  <= s1_evt.px;
      //       best_ask_qty <= s2_new_qty;
      //     end
      //     else begin
      //       // scan upward to next 1
      //       automatic int j;
      //       for (j = best_ask_px; j < LEVELS_P; j++) if (ask_bitmap[j]) begin
      //         best_ask_px  <= j[PRICE_BITS_P-1:0];
      //         best_ask_qty <= /* see note above */;
      //         break;
      //       end
      //     end
      //   end
      // end

      // fixed-latency valid
      // out_valid <= 1'b1; // if you align this with a vpipe shifted from in_valid, it’ll assert exactly PIPE_CYCLES later
    end
  end

  // always_ff @(posedge clk or negedge rst_n) begin
  //   if (!rst_n) begin
  //     vpipe        <= '0;
  //     out_valid    <= 1'b0;
  //     best_bid_px  <= '0;
  //     best_bid_qty <= '0;
  //     best_ask_px  <= '0;
  //     best_ask_qty <= '0;
  //     bid_we       <= 1'b0;
  //     ask_we       <= 1'b0;
  //     bid_px       <= '0;
  //     bid_qty      <= '0;
  //     ask_px       <= '0;
  //     ask_qty      <= '0;
  //   end else begin
  //     // very temporary: just delay in_valid by PIPE_CYCLES_P
  //     vpipe     <= {vpipe[PIPE_CYCLES_P-2:0], in_valid};
  //     out_valid <= vpipe[PIPE_CYCLES_P-1];
  //     bid_we   <= 1'b0; // reset write enables
  //     ask_we   <= 1'b0;

  //     // temp demo behavior: nudge best prices so we see activity
  //     // TODO: replace with real book logic, add BRAM write and read
  //     // Do this with a statemachine case statement for each message type
  //     // First get BRAM working for one message type and then move on to others

  //     if (in_valid) begin
  //       // Find a way to modify BRAM in 2 cycles, this involves reading the current
  //       // current quantity at the price level and then writing back
  //       // the new quantity based on the message type.
  //       case (in_event.msg_type)
  //         MSG_ADD: begin // Increase qty at given price
  //           // For now, just write to BRAM based on side
  //           if (in_event.side == BID) begin
  //             bid_we   <= 1'b1;
  //             bid_px   <= in_event.price_idx;
  //             bid_qty  <= in_event.qty;
  //           end else begin
  //             ask_we   <= 1'b1;
  //             ask_px   <= in_event.price_idx;
  //             ask_qty  <= in_event.qty;
  //           end
  //         end
  //         MSG_MOD: begin
  //           // Modify existing price level, just update quantity
  //           if (in_event.side == BID) begin
  //             bid_we   <= 1'b1;
  //             bid_px   <= in_event.price_idx;
  //             bid_qty  <= in_event.qty; // modify qty at existing price
  //           end else begin
  //             ask_we   <= 1'b1;
  //             ask_px   <= in_event.price_idx;
  //             ask_qty  <= in_event.qty; // modify qty at existing price
  //           end
  //         end
  //         MSG_CXL: begin
  //           // reduce quantity at price level
  //           bid_we   <= 1'b0;
  //           ask_we   <= 1'b0;
  //         end
  //         MSG_TRD: begin
  //           // Trade logic, not implemented yet, just ignore for now
  //           // Removes quantity from best bid/ask
  //         end
  //         default: begin // Never expected
  //           bid_we   <= 1'b0;
  //           ask_we   <= 1'b0;
  //         end
  //       endcase

  //       // Old logic to set best prices
  //       // This is just a placeholder, TODO: real logic will read from BRAM
  //       if (in_event.side == BID) begin
  //         best_bid_px  <= in_event.price_idx;
  //         best_bid_qty <= in_event.qty;
  //       end else begin
  //         best_ask_px  <= in_event.price_idx;
  //         best_ask_qty <= in_event.qty;
  //       end
  //     end
  //   end
  // end
  endgenerate
endmodule
