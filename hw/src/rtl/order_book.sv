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
  logic [LEVELS_P-1:0]       bid_level_valid, ask_level_valid;

  // Pipeline stage registers
  logic                      s0_valid, s1_valid, s2_valid;
  event_t                    s0_event, s1_event;
  logic [QTY_BITS_P-1:0]     s1_old_qty, s1_new_qty, s1_bram_old_qty;

  // best_tracker outputs — wired directly to module outputs (no S3 register).
  logic [PRICE_BITS_P-1:0]   s2_best_bid_px,  s2_best_ask_px;
  logic [QTY_BITS_P-1:0]     s2_best_bid_qty, s2_best_ask_qty;

  // Forwarding state
  logic                      last_valid, last_side;
  logic [PRICE_BITS_P-1:0]   last_addr;
  logic [QTY_BITS_P-1:0]     last_new_qty;

  logic                      overflow_seen;

  // ── Wiring ─────────────────────────────────────────────────────────────────

  assign in_ready = 1'b1;

  // Present the live input price to the synchronous BRAM read ports. The data
  // is then available for the event when it advances from S0 to S1.
  assign rd_bid_addr = in_event.price_idx[ADDR_BITS_P-1:0];
  assign rd_ask_addr = in_event.price_idx[ADDR_BITS_P-1:0];

  // Combinatorial BRAM write from S1 commit — same timing as the mirror BRAMs
  // in best_tracker so the read at S0+1 always sees the committed value.
  assign bid_b_we    = s1_valid && (s1_event.side == BID);
  assign ask_b_we    = s1_valid && (s1_event.side == ASK);
  assign bid_b_addr  = s1_event.price_idx[ADDR_BITS_P-1:0];
  assign ask_b_addr  = s1_event.price_idx[ADDR_BITS_P-1:0];
  assign bid_b_wdata = s1_new_qty;
  assign ask_b_wdata = s1_new_qty;

  initial begin
    if (PIPE_CYCLES_P != 2)
      $error("order_book currently supports PIPE_CYCLES_P=2 only");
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
  // Driven by s1_valid/registers; registered outputs are wired directly to
  // module outputs and are valid at the same posedge s2_valid goes high.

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
    .best_bid_px   (s2_best_bid_px),
    .best_bid_qty  (s2_best_bid_qty),
    .best_ask_px   (s2_best_ask_px),
    .best_ask_qty  (s2_best_ask_qty)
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

  always_comb begin
    s1_new_qty = apply_event(s1_old_qty, s1_event);
    if (s0_event.side == BID)
      s1_bram_old_qty = bid_level_valid[s0_event.price_idx] ? bid_a_rdata : '0;
    else
      s1_bram_old_qty = ask_level_valid[s0_event.price_idx] ? ask_a_rdata : '0;
  end

  // ── S0: accept and latch ───────────────────────────────────────────────────

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s0_valid    <= 1'b0;
      s0_event    <= '0;
    end else begin
      s0_valid <= in_valid;
      if (in_valid)
        s0_event <= in_event;
    end
  end

  // ── S1: resolve old_qty with forwarding ───────────────────────────────────
  // Priority:
  //   1. S1 holds a result for the same (side, price) → forward s1_new_qty.
  //   2. Last committed event hit the same (side, price) → forward last_new_qty.
  //   3. Otherwise: synchronous BRAM read issued from the S0 input event.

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
            (s0_event.price_idx == s1_event.price_idx))
          s1_old_qty <= s1_new_qty;
        else if (last_valid && (s0_event.side == last_side) &&
                 (s0_event.price_idx == last_addr))
          s1_old_qty <= last_new_qty;
        else
          s1_old_qty <= s1_bram_old_qty;
      end
    end
  end

  // ── S2: commit quantity to BRAM ────────────────────────────────────────────
  // Best tracking is handled entirely by best_tracker (instantiated above),
  // which receives the same commit_valid / commit_qty signals and updates its
  // own registered outputs in the same clock cycle.

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      s2_valid        <= 1'b0;
      last_valid      <= 1'b0;
      last_side       <= 1'b0;
      last_addr       <= '0;
      last_new_qty    <= '0;
      overflow_seen   <= 1'b0;
      bid_level_valid <= '0;
      ask_level_valid <= '0;
    end else begin
      s2_valid <= s1_valid;

      if (s1_valid) begin
        if (s1_event.msg_type == MSG_ADD && add_overflow(s1_old_qty, s1_event.qty))
          overflow_seen <= 1'b1;

        last_valid   <= 1'b1;
        last_side    <= s1_event.side;
        last_addr    <= s1_event.price_idx;
        last_new_qty <= s1_new_qty;

        if (s1_event.side == BID)
          bid_level_valid[s1_event.price_idx] <= (s1_new_qty != '0);
        else
          ask_level_valid[s1_event.price_idx] <= (s1_new_qty != '0);
      end else begin
        last_valid <= 1'b0;
      end
    end
  end

  // ── Output: combinatorial from S2 ─────────────────────────────────────────
  // best_tracker registers update at the same posedge s2_valid goes high,
  // so no extra register stage is needed.

  assign out_valid    = s2_valid;
  assign best_bid_px  = s2_best_bid_px;
  assign best_bid_qty = s2_best_bid_qty;
  assign best_ask_px  = s2_best_ask_px;
  assign best_ask_qty = s2_best_ask_qty;

endmodule
