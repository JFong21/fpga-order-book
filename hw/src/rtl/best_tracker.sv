`timescale 1ns/1ps
import order_book_pkg::*;

// Tracks best bid and best ask across all committed quantity updates.
// Receives one commit per cycle from the order_book pipeline (driven by
// s1_valid and the S1 stage registers). Outputs are registered and valid
// the cycle after each commit, aligning with the order_book output stage.
module best_tracker #(
  parameter PRICE_BITS_P = PRICE_BITS,
  parameter QTY_BITS_P   = QTY_BITS,
  parameter LEVELS_P     = LEVELS
)(
  input  logic                      clk,
  input  logic                      rst_n,

  // Driven by s1_valid / S1 registers in order_book.
  input  logic                      commit_valid,
  input  logic                      commit_side,          // BID=0, ASK=1
  input  logic [PRICE_BITS_P-1:0]   commit_px,
  input  logic [QTY_BITS_P-1:0]     commit_qty,           // post-event quantity

  // Reflect state after the last committed event.
  output logic [PRICE_BITS_P-1:0]   best_bid_px,
  output logic [QTY_BITS_P-1:0]     best_bid_qty,
  output logic [PRICE_BITS_P-1:0]   best_ask_px,
  output logic [QTY_BITS_P-1:0]     best_ask_qty
);

  localparam int ADDR_BITS_P = $clog2(LEVELS_P);
  localparam int SEG_W   = 64;              // bits per segment
  localparam int SEG_CNT = LEVELS_P / SEG_W; // 2048/64 = 32 segments

  // Mirror BRAMs: last committed qty per level, used for indexed qty lookup on
  // lost-best events. The main order_book BRAMs serve arithmetic readback.
  logic [ADDR_BITS_P-1:0] bid_mirror_rd_addr, ask_mirror_rd_addr;
  logic [QTY_BITS_P-1:0]  bid_mirror_rdata, ask_mirror_rdata;
  logic                   bid_mirror_we, ask_mirror_we;

  // Occupancy bitmaps: one bit per price level, set when qty != 0.
  logic [LEVELS_P-1:0]    bid_bitmap, ask_bitmap;

  // Priority encoder outputs (combinatorial).
  logic [PRICE_BITS_P-1:0] enc_bid_px, enc_ask_px;
  logic                    enc_bid_found, enc_ask_found;

  logic [PRICE_BITS_P-1:0] best_bid_px_r, best_ask_px_r;
  logic [QTY_BITS_P-1:0]   best_bid_qty_r, best_ask_qty_r;
  logic                    bid_qty_from_mirror, ask_qty_from_mirror;
  // Set when the current best is zeroed; resolved next cycle once bid_bitmap
  // has been updated and the encoder can find the correct replacement.
  logic                    lost_best_bid, lost_best_ask;

  // Registered encoder outputs: break the bitmap→encoder→BRAM-addr timing path.
  // enc_bid_px_r is correct one cycle after bid_bitmap is updated.
  logic [PRICE_BITS_P-1:0] enc_bid_px_r, enc_ask_px_r;
  logic                    enc_bid_found_r, enc_ask_found_r;
  // Delayed lost-best flags: processing uses enc_*_px_r which is 1 cycle behind.
  logic                    lost_best_bid_d, lost_best_ask_d;

  assign bid_mirror_rd_addr = enc_bid_px_r[ADDR_BITS_P-1:0];
  assign ask_mirror_rd_addr = enc_ask_px_r[ADDR_BITS_P-1:0];
  assign bid_mirror_we      = commit_valid && (commit_side == BID);
  assign ask_mirror_we      = commit_valid && (commit_side == ASK);

  assign best_bid_px  = best_bid_px_r;
  assign best_ask_px  = best_ask_px_r;
  assign best_bid_qty = bid_qty_from_mirror ? bid_mirror_rdata : best_bid_qty_r;
  assign best_ask_qty = ask_qty_from_mirror ? ask_mirror_rdata : best_ask_qty_r;

  bram_2p #(.AW(ADDR_BITS_P), .DW(QTY_BITS_P)) bid_mirror_bram (
    .clk    (clk),
    .a_we   (1'b0),
    .a_addr (bid_mirror_rd_addr),
    .a_wdata('0),
    .a_rdata(bid_mirror_rdata),
    .b_we   (bid_mirror_we),
    .b_addr (commit_px[ADDR_BITS_P-1:0]),
    .b_wdata(commit_qty),
    .b_rdata()
  );

  bram_2p #(.AW(ADDR_BITS_P), .DW(QTY_BITS_P)) ask_mirror_bram (
    .clk    (clk),
    .a_we   (1'b0),
    .a_addr (ask_mirror_rd_addr),
    .a_wdata('0),
    .a_rdata(ask_mirror_rdata),
    .b_we   (ask_mirror_we),
    .b_addr (commit_px[ADDR_BITS_P-1:0]),
    .b_wdata(commit_qty),
    .b_rdata()
  );

  // find_best_bid: highest set bit (most valuable bid).
  // 2-level segmented encoder: 32 segs × 64 bits → ~15 logic levels vs ~440.
  function automatic [PRICE_BITS_P-1:0] find_best_bid(
    input logic [LEVELS_P-1:0] bmap
  );
    logic [SEG_CNT-1:0] seg_or;
    logic [4:0]         seg_idx;
    logic [SEG_W-1:0]   seg_data;
    logic [5:0]         bit_idx;
    logic               found;
    begin
      // Level 1: OR-reduce each 64-bit segment.
      for (int s = 0; s < SEG_CNT; s++)
        seg_or[s] = |bmap[s*SEG_W +: SEG_W];

      // Level 2: highest non-empty segment.
      seg_idx = '0; found = 1'b0;
      for (int s = SEG_CNT-1; s >= 0; s--)
        if (!found && seg_or[s]) begin seg_idx = 5'(s); found = 1'b1; end

      // Mux out the selected segment (constant-range slices → pure wiring).
      seg_data = '0;
      for (int s = 0; s < SEG_CNT; s++)
        if (5'(s) == seg_idx) seg_data = bmap[s*SEG_W +: SEG_W];

      // Level 3: highest set bit within segment.
      bit_idx = '0; found = 1'b0;
      for (int b = SEG_W-1; b >= 0; b--)
        if (!found && seg_data[b]) begin bit_idx = 6'(b); found = 1'b1; end

      find_best_bid = {seg_idx, bit_idx};
    end
  endfunction

  // find_best_ask: lowest set bit (most valuable ask).
  function automatic [PRICE_BITS_P-1:0] find_best_ask(
    input logic [LEVELS_P-1:0] bmap
  );
    logic [SEG_CNT-1:0] seg_or;
    logic [4:0]         seg_idx;
    logic [SEG_W-1:0]   seg_data;
    logic [5:0]         bit_idx;
    logic               found;
    begin
      // Level 1: OR-reduce each 64-bit segment.
      for (int s = 0; s < SEG_CNT; s++)
        seg_or[s] = |bmap[s*SEG_W +: SEG_W];

      // Level 2: lowest non-empty segment.
      seg_idx = '0; found = 1'b0;
      for (int s = 0; s < SEG_CNT; s++)
        if (!found && seg_or[s]) begin seg_idx = 5'(s); found = 1'b1; end

      // Mux out the selected segment.
      seg_data = '0;
      for (int s = 0; s < SEG_CNT; s++)
        if (5'(s) == seg_idx) seg_data = bmap[s*SEG_W +: SEG_W];

      // Level 3: lowest set bit within segment.
      bit_idx = '0; found = 1'b0;
      for (int b = 0; b < SEG_W; b++)
        if (!found && seg_data[b]) begin bit_idx = 6'(b); found = 1'b1; end

      find_best_ask = {seg_idx, bit_idx};
    end
  endfunction

  // Encoder reads the registered bitmap: path starts from a stable FF output
  // so it is not chained to the combinatorial arithmetic in the commit path.
  always_comb begin
    enc_bid_px    = find_best_bid(bid_bitmap);
    enc_ask_px    = find_best_ask(ask_bitmap);
    enc_bid_found = |bid_bitmap;
    enc_ask_found = |ask_bitmap;
  end

  // Register encoder outputs and lost-best delay flags.
  // Critical: breaks bitmap→encoder→BRAM-read-addr path across a FF boundary.
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      enc_bid_px_r    <= '0;
      enc_ask_px_r    <= '0;
      enc_bid_found_r <= 1'b0;
      enc_ask_found_r <= 1'b0;
      lost_best_bid_d <= 1'b0;
      lost_best_ask_d <= 1'b0;
    end else begin
      enc_bid_px_r    <= enc_bid_px;
      enc_ask_px_r    <= enc_ask_px;
      enc_bid_found_r <= enc_bid_found;
      enc_ask_found_r <= enc_ask_found;
      lost_best_bid_d <= lost_best_bid;
      lost_best_ask_d <= lost_best_ask;
    end
  end

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      best_bid_px_r       <= '0;
      best_bid_qty_r      <= '0;
      best_ask_px_r       <= '0;
      best_ask_qty_r      <= '0;
      bid_qty_from_mirror <= 1'b0;
      ask_qty_from_mirror <= 1'b0;
      lost_best_bid       <= 1'b0;
      lost_best_ask       <= 1'b0;
      bid_bitmap          <= '0;
      ask_bitmap          <= '0;
    end else begin
      // Settle qty from mirror BRAM read issued the previous cycle.
      if (bid_qty_from_mirror) begin
        best_bid_qty_r      <= bid_mirror_rdata;
        bid_qty_from_mirror <= 1'b0;
      end

      if (ask_qty_from_mirror) begin
        best_ask_qty_r      <= ask_mirror_rdata;
        ask_qty_from_mirror <= 1'b0;
      end

      // Cycle 1 after lost-best commit: bitmap updated, encoder running.
      // Clear the flag so _d picks it up next cycle; don't process yet because
      // enc_bid_px_r is still the stale pre-commit value this cycle.
      if (lost_best_bid) lost_best_bid <= 1'b0;
      if (lost_best_ask) lost_best_ask <= 1'b0;

      // Cycle 2 after lost-best commit: enc_*_px_r is now correct (registered
      // from the previous cycle's encoder result on the updated bitmap).
      // Mirror BRAM read address is enc_*_px_r; data arrives this cycle's NBA.
      if (lost_best_bid_d) begin
        best_bid_px_r       <= enc_bid_found_r ? enc_bid_px_r : '0;
        bid_qty_from_mirror <= enc_bid_found_r;
      end

      if (lost_best_ask_d) begin
        best_ask_px_r       <= enc_ask_found_r ? enc_ask_px_r : '0;
        ask_qty_from_mirror <= enc_ask_found_r;
      end

      if (commit_valid) begin
        if (commit_side == BID) begin
          bid_bitmap[commit_px] <= (commit_qty != '0);

          if (commit_qty != '0) begin
            // Fast path: new best or update at current best.
            if (best_bid_qty == '0 || commit_px >= best_bid_px) begin
              best_bid_px_r       <= commit_px;
              best_bid_qty_r      <= commit_qty;
              bid_qty_from_mirror <= 1'b0;
            end
          end else if (commit_px == best_bid_px) begin
            // Slow path: current best zeroed. bitmap bit clears at this posedge;
            // encoder sees the updated bitmap next cycle via lost_best_bid.
            best_bid_px_r       <= '0;
            best_bid_qty_r      <= '0;
            bid_qty_from_mirror <= 1'b0;
            lost_best_bid       <= 1'b1;
          end

        end else begin
          ask_bitmap[commit_px] <= (commit_qty != '0);

          if (commit_qty != '0) begin
            // Fast path: new best or update at current best.
            if (best_ask_qty == '0 || commit_px <= best_ask_px) begin
              best_ask_px_r       <= commit_px;
              best_ask_qty_r      <= commit_qty;
              ask_qty_from_mirror <= 1'b0;
            end
          end else if (commit_px == best_ask_px) begin
            // Slow path: same as bid side.
            best_ask_px_r       <= '0;
            best_ask_qty_r      <= '0;
            ask_qty_from_mirror <= 1'b0;
            lost_best_ask       <= 1'b1;
          end
        end
      end
    end
  end

endmodule
