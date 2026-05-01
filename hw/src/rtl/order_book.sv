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
  output logic                         in_ready,

  // Egress
  output logic                         out_valid,
  output logic [PRICE_BITS_P-1:0]      best_bid_px,
  output logic [QTY_BITS_P-1:0]        best_bid_qty,
  output logic [PRICE_BITS_P-1:0]      best_ask_px,
  output logic [QTY_BITS_P-1:0]        best_ask_qty
);

  localparam int ADDR_BITS_P = $clog2(LEVELS_P);

  // Kept as explicit probes for simulation visibility while the architecture
  // is being refined toward a more BRAM-centric implementation.
  logic                      bid_we, ask_we;
  logic [PRICE_BITS_P-1:0]   bid_px, ask_px;
  logic [QTY_BITS_P-1:0]     bid_qty, ask_qty;

  logic [ADDR_BITS_P-1:0]    rd_bid_addr, rd_ask_addr;
  logic [QTY_BITS_P-1:0]     bid_a_rdata, ask_a_rdata;
  logic                      bid_b_we, ask_b_we;
  logic [ADDR_BITS_P-1:0]    bid_b_addr, ask_b_addr;
  logic [QTY_BITS_P-1:0]     bid_b_wdata, ask_b_wdata;

  logic                      s0_valid, s1_valid, s2_valid;
  event_t                    s0_event, s1_event, s2_event;
  logic [QTY_BITS_P-1:0]     s1_old_qty, s1_new_qty;
  logic [QTY_BITS_P-1:0]     s2_new_qty;
  logic [PRICE_BITS_P-1:0]   s2_best_bid_px, s2_best_ask_px;
  logic [QTY_BITS_P-1:0]     s2_best_bid_qty, s2_best_ask_qty;

  logic                      last_valid, last_side;
  logic [PRICE_BITS_P-1:0]   last_addr;
  logic [QTY_BITS_P-1:0]     last_new_qty;

  logic                      overflow_seen;

  logic [QTY_BITS_P-1:0]     bid_shadow [0:LEVELS_P-1];
  logic [QTY_BITS_P-1:0]     ask_shadow [0:LEVELS_P-1];

  integer idx;

  assign in_ready = 1'b1;

  assign bid_we  = bid_b_we;
  assign ask_we  = ask_b_we;
  assign bid_px  = {{(PRICE_BITS_P-ADDR_BITS_P){1'b0}}, bid_b_addr};
  assign ask_px  = {{(PRICE_BITS_P-ADDR_BITS_P){1'b0}}, ask_b_addr};
  assign bid_qty = bid_b_wdata;
  assign ask_qty = ask_b_wdata;

  initial begin
    if (PIPE_CYCLES_P != 3) begin
      $error("order_book currently supports PIPE_CYCLES_P=3 only");
    end
  end

  bram_2p #(
    .AW(ADDR_BITS_P),
    .DW(QTY_BITS_P)
  ) bid_bram (
    .clk    (clk),
    .a_we   (1'b0),
    .a_addr (rd_bid_addr),
    .a_wdata('0),
    .a_rdata(bid_a_rdata),
    .b_we   (bid_b_we),
    .b_addr (bid_b_addr),
    .b_wdata(bid_b_wdata),
    .b_rdata()
  );

  bram_2p #(
    .AW(ADDR_BITS_P),
    .DW(QTY_BITS_P)
  ) ask_bram (
    .clk    (clk),
    .a_we   (1'b0),
    .a_addr (rd_ask_addr),
    .a_wdata('0),
    .a_rdata(ask_a_rdata),
    .b_we   (ask_b_we),
    .b_addr (ask_b_addr),
    .b_wdata(ask_b_wdata),
    .b_rdata()
  );

  function automatic logic add_overflow(
    input [QTY_BITS_P-1:0] lhs,
    input [QTY_BITS_P-1:0] rhs
  );
    logic [QTY_BITS_P:0] sum_ext;
    begin
      sum_ext = {1'b0, lhs} + {1'b0, rhs};
      add_overflow = sum_ext[QTY_BITS_P];
    end
  endfunction

  function automatic [QTY_BITS_P-1:0] sat_add(
    input [QTY_BITS_P-1:0] lhs,
    input [QTY_BITS_P-1:0] rhs
  );
    logic [QTY_BITS_P:0] sum_ext;
    begin
      sum_ext = {1'b0, lhs} + {1'b0, rhs};
      if (sum_ext[QTY_BITS_P]) begin
        sat_add = '1;
      end else begin
        sat_add = sum_ext[QTY_BITS_P-1:0];
      end
    end
  endfunction

  function automatic [QTY_BITS_P-1:0] clamp_sub(
    input [QTY_BITS_P-1:0] lhs,
    input [QTY_BITS_P-1:0] rhs
  );
    begin
      if (lhs >= rhs) begin
        clamp_sub = lhs - rhs;
      end else begin
        clamp_sub = '0;
      end
    end
  endfunction

  function automatic [QTY_BITS_P-1:0] apply_event(
    input [QTY_BITS_P-1:0] old_qty,
    input event_t          evt
  );
    begin
      unique case (evt.msg_type)
        MSG_ADD: apply_event = sat_add(old_qty, evt.qty);
        MSG_MOD: apply_event = evt.qty;
        MSG_CXL: apply_event = clamp_sub(old_qty, evt.qty);
        MSG_TRD: apply_event = clamp_sub(old_qty, evt.qty);
        default: apply_event = old_qty;
      endcase
    end
  endfunction

  function automatic [QTY_BITS_P-1:0] bid_qty_after_update(
    input [PRICE_BITS_P-1:0] update_addr,
    input [QTY_BITS_P-1:0]   update_qty,
    input logic              update_en,
    input int                query_idx
  );
    begin
      if (update_en && (query_idx == update_addr)) begin
        bid_qty_after_update = update_qty;
      end else begin
        bid_qty_after_update = bid_shadow[query_idx];
      end
    end
  endfunction

  function automatic [QTY_BITS_P-1:0] ask_qty_after_update(
    input [PRICE_BITS_P-1:0] update_addr,
    input [QTY_BITS_P-1:0]   update_qty,
    input logic              update_en,
    input int                query_idx
  );
    begin
      if (update_en && (query_idx == update_addr)) begin
        ask_qty_after_update = update_qty;
      end else begin
        ask_qty_after_update = ask_shadow[query_idx];
      end
    end
  endfunction

  always_comb begin
    s1_new_qty = apply_event(s1_old_qty, s1_event);
  end

  // S0: accept the incoming event and drive the BRAM read probes.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_valid    <= 1'b0;
      s0_event    <= '0;
      rd_bid_addr <= '0;
      rd_ask_addr <= '0;
    end else begin
      s0_valid <= in_valid;
      if (in_valid) begin
        s0_event <= in_event;
        if (in_event.side == BID) begin
          rd_bid_addr <= in_event.price_idx[ADDR_BITS_P-1:0];
        end else begin
          rd_ask_addr <= in_event.price_idx[ADDR_BITS_P-1:0];
        end
      end
    end
  end

  // S1: resolve the old quantity for the accepted event. Forward in-flight
  // updates first, then fall back to the shadow state.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s1_valid   <= 1'b0;
      s1_event   <= '0;
      s1_old_qty <= '0;
    end else begin
      s1_valid <= s0_valid;
      if (s0_valid) begin
        s1_event <= s0_event;
        if (s1_valid && (s0_event.side == s1_event.side) &&
            (s0_event.price_idx == s1_event.price_idx)) begin
          s1_old_qty <= s1_new_qty;
        end else if (last_valid && (s0_event.side == last_side) &&
                     (s0_event.price_idx == last_addr)) begin
          s1_old_qty <= last_new_qty;
        end else if (s0_event.side == BID) begin
          s1_old_qty <= bid_shadow[s0_event.price_idx];
        end else begin
          s1_old_qty <= ask_shadow[s0_event.price_idx];
        end
      end
    end
  end

  // S2: commit the new quantity to mirrored book state and prepare the best
  // levels that will be published one cycle later.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s2_valid        <= 1'b0;
      s2_event        <= '0;
      s2_new_qty      <= '0;
      s2_best_bid_px  <= '0;
      s2_best_bid_qty <= '0;
      s2_best_ask_px  <= '0;
      s2_best_ask_qty <= '0;
      bid_b_we        <= 1'b0;
      ask_b_we        <= 1'b0;
      bid_b_addr      <= '0;
      ask_b_addr      <= '0;
      bid_b_wdata     <= '0;
      ask_b_wdata     <= '0;
      last_valid      <= 1'b0;
      last_side       <= 1'b0;
      last_addr       <= '0;
      last_new_qty    <= '0;
      overflow_seen   <= 1'b0;

      for (idx = 0; idx < LEVELS_P; idx = idx + 1) begin
        bid_shadow[idx] <= '0;
        ask_shadow[idx] <= '0;
      end
    end else begin
      s2_valid   <= s1_valid;
      s2_event   <= s1_event;
      s2_new_qty <= s1_new_qty;

      bid_b_we <= 1'b0;
      ask_b_we <= 1'b0;

      if (s1_valid) begin
        if ((s1_event.msg_type == MSG_ADD) && add_overflow(s1_old_qty, s1_event.qty)) begin
          overflow_seen <= 1'b1;
        end

        if (s1_event.side == BID) begin
          bid_b_we    <= 1'b1;
          bid_b_addr  <= s1_event.price_idx[ADDR_BITS_P-1:0];
          bid_b_wdata <= s1_new_qty;
          bid_shadow[s1_event.price_idx] <= s1_new_qty;

          s2_best_bid_px  <= '0;
          s2_best_bid_qty <= '0;
          for (idx = LEVELS_P - 1; idx >= 0; idx = idx - 1) begin
            if (bid_qty_after_update(s1_event.price_idx, s1_new_qty, 1'b1, idx) != '0) begin
              s2_best_bid_px  <= idx[PRICE_BITS_P-1:0];
              s2_best_bid_qty <= bid_qty_after_update(s1_event.price_idx, s1_new_qty, 1'b1, idx);
              break;
            end
          end

          s2_best_ask_px  <= '0;
          s2_best_ask_qty <= '0;
          for (idx = 0; idx < LEVELS_P; idx = idx + 1) begin
            if (ask_shadow[idx] != '0) begin
              s2_best_ask_px  <= idx[PRICE_BITS_P-1:0];
              s2_best_ask_qty <= ask_shadow[idx];
              break;
            end
          end
        end else begin
          ask_b_we    <= 1'b1;
          ask_b_addr  <= s1_event.price_idx[ADDR_BITS_P-1:0];
          ask_b_wdata <= s1_new_qty;
          ask_shadow[s1_event.price_idx] <= s1_new_qty;

          s2_best_ask_px  <= '0;
          s2_best_ask_qty <= '0;
          for (idx = 0; idx < LEVELS_P; idx = idx + 1) begin
            if (ask_qty_after_update(s1_event.price_idx, s1_new_qty, 1'b1, idx) != '0) begin
              s2_best_ask_px  <= idx[PRICE_BITS_P-1:0];
              s2_best_ask_qty <= ask_qty_after_update(s1_event.price_idx, s1_new_qty, 1'b1, idx);
              break;
            end
          end

          s2_best_bid_px  <= '0;
          s2_best_bid_qty <= '0;
          for (idx = LEVELS_P - 1; idx >= 0; idx = idx - 1) begin
            if (bid_shadow[idx] != '0) begin
              s2_best_bid_px  <= idx[PRICE_BITS_P-1:0];
              s2_best_bid_qty <= bid_shadow[idx];
              break;
            end
          end
        end

        last_valid   <= 1'b1;
        last_side    <= s1_event.side;
        last_addr    <= s1_event.price_idx;
        last_new_qty <= s1_new_qty;
      end else begin
        last_valid <= 1'b0;
      end
    end
  end

  // S3: publish the committed best bid/ask for the accepted event.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      out_valid    <= 1'b0;
      best_bid_px  <= '0;
      best_bid_qty <= '0;
      best_ask_px  <= '0;
      best_ask_qty <= '0;
    end else begin
      out_valid <= s2_valid;
      if (s2_valid) begin
        best_bid_px  <= s2_best_bid_px;
        best_bid_qty <= s2_best_bid_qty;
        best_ask_px  <= s2_best_ask_px;
        best_ask_qty <= s2_best_ask_qty;
      end
    end
  end
endmodule
