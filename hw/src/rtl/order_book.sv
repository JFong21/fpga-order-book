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

  // BRAM port signals
  logic [ADDR_BITS_P-1:0]    rd_bid_addr, rd_ask_addr;
  logic [QTY_BITS_P-1:0]     bid_a_rdata, ask_a_rdata;
  logic                      bid_b_we,    ask_b_we;
  logic [ADDR_BITS_P-1:0]    bid_b_addr,  ask_b_addr;
  logic [QTY_BITS_P-1:0]     bid_b_wdata, ask_b_wdata;

  // Pipeline stage registers
  logic                      s0_valid, s1_valid;
  // s1_valid delayed through the best tracker: out_valid = out_pipe[TRACK_LAT-1]
  localparam int TRACK_LAT = 4;   // best_tracker latency from commit (S1) to outputs
  logic [TRACK_LAT-1:0]      out_pipe;
  event_t                    s0_event, s1_event;
  logic [QTY_BITS_P-1:0]     s1_old_qty, s1_new_qty;

  // best_tracker outputs
  logic [PRICE_BITS_P-1:0]   s1_best_bid_px,  s1_best_ask_px;
  logic [QTY_BITS_P-1:0]     s1_best_bid_qty, s1_best_ask_qty;

  // Forwarding state
  logic                      last_valid, last_side;
  logic [PRICE_BITS_P-1:0]   last_addr;
  logic [QTY_BITS_P-1:0]     last_new_qty;

  logic                      overflow_seen;

  // Post-reset flush: count 0..LEVELS_P-1 writing zero to every BRAM address
  // via port B. MSB going high signals done; in_ready held low until then.
  logic [ADDR_BITS_P:0]      flush_cnt;
  logic                      flushing;

  assign flushing = ~flush_cnt[ADDR_BITS_P];
  assign in_ready = ~flushing;

  // ── Wiring ─────────────────────────────────────────────────────────────────

  assign rd_bid_addr = in_event.price_idx[ADDR_BITS_P-1:0];
  assign rd_ask_addr = in_event.price_idx[ADDR_BITS_P-1:0];

  assign bid_b_we    = flushing ? 1'b1                          : (s1_valid && (s1_event.side == BID));
  assign ask_b_we    = flushing ? 1'b1                          : (s1_valid && (s1_event.side == ASK));
  assign bid_b_addr  = flushing ? flush_cnt[ADDR_BITS_P-1:0]   : s1_event.price_idx[ADDR_BITS_P-1:0];
  assign ask_b_addr  = flushing ? flush_cnt[ADDR_BITS_P-1:0]   : s1_event.price_idx[ADDR_BITS_P-1:0];
  assign bid_b_wdata = flushing ? '0                            : s1_new_qty;
  assign ask_b_wdata = flushing ? '0                            : s1_new_qty;

  initial begin
    // accept edge -> S0, S1 commit, then TRACK_LAT cycles in best_tracker
    if (PIPE_CYCLES_P != 1 + TRACK_LAT)
      $error("order_book: PIPE_CYCLES_P must be %0d", 1 + TRACK_LAT);
  end

  // ── BRAM instances ─────────────────────────────────────────────────────────

  bram_2p #(.AW(ADDR_BITS_P), .DW(QTY_BITS_P)) bid_bram (
    .clk    (clk),
    .a_we   (1'b0),     .a_addr(rd_bid_addr), .a_wdata('0), .a_rdata(bid_a_rdata),
    .b_we   (bid_b_we), .b_addr(bid_b_addr),  .b_wdata(bid_b_wdata),              .b_rdata()
  );

  bram_2p #(.AW(ADDR_BITS_P), .DW(QTY_BITS_P)) ask_bram (
    .clk    (clk),
    .a_we   (1'b0),     .a_addr(rd_ask_addr), .a_wdata('0), .a_rdata(ask_a_rdata),
    .b_we   (ask_b_we), .b_addr(ask_b_addr),  .b_wdata(ask_b_wdata),              .b_rdata()
  );

  // ── Best tracker ───────────────────────────────────────────────────────────

  best_tracker #(
    .PRICE_BITS_P (PRICE_BITS_P),
    .QTY_BITS_P   (QTY_BITS_P),
    .LEVELS_P     (LEVELS_P)
  ) u_best (
    .clk          (clk),
    .rst_n        (rst_n),
    .commit_valid (s1_valid),
    .commit_side  (s1_event.side),
    .commit_px    (s1_event.price_idx),
    .commit_qty   (s1_new_qty),
    .best_bid_px   (s1_best_bid_px),
    .best_bid_qty  (s1_best_bid_qty),
    .best_ask_px   (s1_best_ask_px),
    .best_ask_qty  (s1_best_ask_qty)
  );

  // ── Quantity arithmetic ────────────────────────────────────────────────────

  function automatic logic add_overflow(
    input [QTY_BITS_P-1:0] lhs, rhs
  );
    logic [QTY_BITS_P:0] s;
    begin s = {1'b0,lhs} + {1'b0,rhs}; add_overflow = s[QTY_BITS_P]; end
  endfunction

  function automatic [QTY_BITS_P-1:0] sat_add(
    input [QTY_BITS_P-1:0] lhs, rhs
  );
    logic [QTY_BITS_P:0] s;
    begin s = {1'b0,lhs} + {1'b0,rhs}; sat_add = s[QTY_BITS_P] ? '1 : s[QTY_BITS_P-1:0]; end
  endfunction

  function automatic [QTY_BITS_P-1:0] clamp_sub(
    input [QTY_BITS_P-1:0] lhs, rhs
  );
    begin clamp_sub = (lhs >= rhs) ? lhs - rhs : '0; end
  endfunction

  function automatic [QTY_BITS_P-1:0] apply_event(
    input [QTY_BITS_P-1:0] old_qty,
    input event_t           evt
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

  // ── S1 combinatorial new_qty ───────────────────────────────────────────────

  always_comb
    s1_new_qty = apply_event(s1_old_qty, s1_event);

  // ── Flush counter ─────────────────────────────────────────────────────────

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)        flush_cnt <= '0;
    else if (flushing) flush_cnt <= flush_cnt + 1'b1;
  end

  // ── S0: accept and latch ───────────────────────────────────────────────────

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_valid <= 1'b0;
      s0_event <= '0;
    end else begin
      s0_valid <= in_valid && ~flushing;
      if (in_valid)
        s0_event <= in_event;
    end
  end

  // ── S1: resolve old_qty, commit, track forwarding ─────────────────────────
  // Priority for old_qty:
  //   1. S1 currently holds a result for same (side, price) → forward s1_new_qty.
  //   2. Last committed event was same (side, price) → forward last_new_qty.
  //   3. Otherwise: BRAM read from S0. Clean post-flush, no validity mask needed.

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s1_valid      <= 1'b0;
      out_pipe      <= '0;
      s1_event      <= '0;
      s1_old_qty    <= '0;
      last_valid    <= 1'b0;
      last_side     <= 1'b0;
      last_addr     <= '0;
      last_new_qty  <= '0;
      overflow_seen <= 1'b0;
    end else begin
      // Snapshot current S1 commit into forwarding registers before S1 updates.
      if (s1_valid) begin
        if (s1_event.msg_type == MSG_ADD && add_overflow(s1_old_qty, s1_event.qty))
          overflow_seen <= 1'b1;
        last_valid   <= 1'b1;
        last_side    <= s1_event.side;
        last_addr    <= s1_event.price_idx;
        last_new_qty <= s1_new_qty;
      end else begin
        last_valid <= 1'b0;
      end

      // Advance pipeline.
      out_pipe <= {out_pipe[TRACK_LAT-2:0], s1_valid};
      s1_valid <= s0_valid;
      if (s0_valid) begin
        s1_event <= s0_event;
        if (s1_valid && (s0_event.side == s1_event.side) &&
            (s0_event.price_idx == s1_event.price_idx))
          s1_old_qty <= s1_new_qty;                                    // Path 1
        else if (last_valid && (s0_event.side == last_side) &&
                 (s0_event.price_idx == last_addr))
          s1_old_qty <= last_new_qty;                                  // Path 2
        else
          s1_old_qty <= (s0_event.side == BID) ? bid_a_rdata : ask_a_rdata; // Path 3
      end
    end
  end

  // ── Outputs ───────────────────────────────────────────────────────────────

  assign out_valid    = out_pipe[TRACK_LAT-1];
  assign best_bid_px  = s1_best_bid_px;
  assign best_bid_qty = s1_best_bid_qty;
  assign best_ask_px  = s1_best_ask_px;
  assign best_ask_qty = s1_best_ask_qty;

endmodule
