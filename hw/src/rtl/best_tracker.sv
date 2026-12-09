`timescale 1ns/1ps
import order_book_pkg::*;

// Best bid and best ask after every committed update, one commit per cycle,
// fixed latency. See best_side for the pipeline.
module best_tracker #(
  parameter PRICE_BITS_P = PRICE_BITS,
  parameter QTY_BITS_P   = QTY_BITS,
  parameter LEVELS_P     = LEVELS
)(
  input  logic                      clk,
  input  logic                      rst_n,

  input  logic                      commit_valid,
  input  logic                      commit_side,          // BID=0, ASK=1
  input  logic [PRICE_BITS_P-1:0]   commit_px,
  input  logic [QTY_BITS_P-1:0]     commit_qty,           // post-event quantity

  // State after commit N, BEST_LATENCY cycles after commit N's cycle.
  output logic [PRICE_BITS_P-1:0]   best_bid_px,
  output logic [QTY_BITS_P-1:0]     best_bid_qty,
  output logic [PRICE_BITS_P-1:0]   best_ask_px,
  output logic [QTY_BITS_P-1:0]     best_ask_qty
);

  best_side #(.PRICE_BITS_P(PRICE_BITS_P), .QTY_BITS_P(QTY_BITS_P), .LEVELS_P(LEVELS_P),
              .HIGHEST(1)) u_bid (
    .clk, .rst_n,
    .commit_valid (commit_valid && commit_side == BID),
    .commit_px, .commit_qty,
    .best_px (best_bid_px), .best_qty (best_bid_qty)
  );

  best_side #(.PRICE_BITS_P(PRICE_BITS_P), .QTY_BITS_P(QTY_BITS_P), .LEVELS_P(LEVELS_P),
              .HIGHEST(0)) u_ask (
    .clk, .rst_n,
    .commit_valid (commit_valid && commit_side == ASK),
    .commit_px, .commit_qty,
    .best_px (best_ask_px), .best_qty (best_ask_qty)
  );

endmodule

// One side of the book. Every commit goes through the same pipeline, so there
// is no fast or slow path and the result for every commit is ready at the same
// point, even when commits arrive back to back.
//
//   commit cycle C  bitmap[px] <= (qty != 0)                         lands at C+1
//   C+1             per 64-bit segment: non-empty flag and best bit  -> seg_* regs
//   C+2             best segment, then px                            -> px_r
//   C+3             mirror BRAM read at px_r                         -> outputs
//
// The mirror BRAM holds each level's quantity. Its writes are delayed by two
// cycles so that at the read edge it holds exactly the commits up to C: commit
// C's write lands at C+3, the same edge px_r is registered, and commit C+1's
// write lands on the read edge itself, where the read sees the old contents
// (read-first). BEST_LATENCY = 4: outputs for commit C are valid after edge C+4.
module best_side #(
  parameter PRICE_BITS_P = PRICE_BITS,
  parameter QTY_BITS_P   = QTY_BITS,
  parameter LEVELS_P     = LEVELS,
  parameter bit HIGHEST  = 1           // 1: best is the highest level (bids)
)(
  input  logic                      clk,
  input  logic                      rst_n,
  input  logic                      commit_valid,
  input  logic [PRICE_BITS_P-1:0]   commit_px,
  input  logic [QTY_BITS_P-1:0]     commit_qty,
  output logic [PRICE_BITS_P-1:0]   best_px,
  output logic [QTY_BITS_P-1:0]     best_qty
);

  localparam int AW      = $clog2(LEVELS_P);
  localparam int SEG_W   = 64;
  localparam int SEG_CNT = LEVELS_P / SEG_W;
  localparam int SEG_AW  = (SEG_CNT > 1) ? $clog2(SEG_CNT) : 1;
  localparam int BIT_AW  = $clog2(SEG_W);

  initial begin
    if (LEVELS_P % SEG_W != 0 || SEG_CNT < 2)
      $error("best_side: LEVELS_P must be a multiple of %0d, at least %0d", SEG_W, 2*SEG_W);
  end

  // ── Occupancy bitmap ─────────────────────────────────────────────────────
  logic [LEVELS_P-1:0] bitmap;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)            bitmap <= '0;
    else if (commit_valid) bitmap[commit_px[AW-1:0]] <= (commit_qty != '0);
  end

  // ── Stage 1: per-segment non-empty flag and best bit ────────────────────
  function automatic logic [BIT_AW-1:0] seg_best(input logic [SEG_W-1:0] d);
    logic [BIT_AW-1:0] idx;
    begin
      idx = '0;
      if (HIGHEST) begin
        for (int b = 0; b < SEG_W; b++)         if (d[b]) idx = BIT_AW'(b);
      end else begin
        for (int b = SEG_W-1; b >= 0; b--)      if (d[b]) idx = BIT_AW'(b);
      end
      seg_best = idx;
    end
  endfunction

  logic [SEG_CNT-1:0]    seg_nz;
  logic [BIT_AW-1:0]     seg_bit [SEG_CNT];

  for (genvar s = 0; s < SEG_CNT; s++) begin : g_seg
    always_ff @(posedge clk or negedge rst_n) begin
      if (!rst_n) begin
        seg_nz[s]  <= 1'b0;
        seg_bit[s] <= '0;
      end else begin
        seg_nz[s]  <= |bitmap[s*SEG_W +: SEG_W];
        seg_bit[s] <= seg_best(bitmap[s*SEG_W +: SEG_W]);
      end
    end
  end

  // ── Stage 2: best segment, then price ───────────────────────────────────
  logic [SEG_AW-1:0]       seg_sel;
  logic [PRICE_BITS_P-1:0] px_r;
  logic                    found_r;

  always_comb begin
    seg_sel = '0;
    if (HIGHEST) begin
      for (int s = 0; s < SEG_CNT; s++)         if (seg_nz[s]) seg_sel = SEG_AW'(s);
    end else begin
      for (int s = SEG_CNT-1; s >= 0; s--)      if (seg_nz[s]) seg_sel = SEG_AW'(s);
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      px_r    <= '0;
      found_r <= 1'b0;
    end else begin
      found_r <= |seg_nz;
      px_r    <= (|seg_nz) ? PRICE_BITS_P'({seg_sel, seg_bit[seg_sel]}) : '0;
    end
  end

  // ── Mirror BRAM, writes delayed two cycles ──────────────────────────────
  logic [1:0]              wr_v;
  logic [AW-1:0]           wr_px [2];
  logic [QTY_BITS_P-1:0]   wr_q  [2];

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      wr_v[0] <= 1'b0; wr_v[1] <= 1'b0;
    end else begin
      wr_v[0] <= commit_valid;
      wr_v[1] <= wr_v[0];
    end
  end

  always_ff @(posedge clk) begin
    wr_px[0] <= commit_px[AW-1:0];  wr_q[0] <= commit_qty;
    wr_px[1] <= wr_px[0];           wr_q[1] <= wr_q[0];
  end

  logic [QTY_BITS_P-1:0] mirror_rdata;

  bram_2p #(.AW(AW), .DW(QTY_BITS_P)) mirror (
    .clk     (clk),
    .a_we    (1'b0),
    .a_addr  (px_r[AW-1:0]),
    .a_wdata ('0),
    .a_rdata (mirror_rdata),
    .b_we    (wr_v[1]),
    .b_addr  (wr_px[1]),
    .b_wdata (wr_q[1]),
    .b_rdata ()
  );

  // ── Stage 3: outputs ────────────────────────────────────────────────────
  logic [PRICE_BITS_P-1:0] px_q;
  logic                    found_q;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      px_q    <= '0;
      found_q <= 1'b0;
    end else begin
      px_q    <= px_r;
      found_q <= found_r;
    end
  end

  assign best_px  = px_q;
  assign best_qty = found_q ? mirror_rdata : '0;

endmodule
