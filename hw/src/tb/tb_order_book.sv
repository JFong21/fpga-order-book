`timescale 1ns/1ps
import order_book_pkg::*;

module tb_order_book;
  logic clk = 0;
  always #5 clk = ~clk;

  logic   rst_n = 0;
  logic   in_valid;
  event_t in_event;
  logic   in_ready;

  logic                    out_valid;
  logic [PRICE_BITS-1:0]   best_bid_px, best_ask_px;
  logic [QTY_BITS-1:0]     best_bid_qty, best_ask_qty;

  logic [QTY_BITS-1:0] ref_bid [0:LEVELS-1];
  logic [QTY_BITS-1:0] ref_ask [0:LEVELS-1];

  int    err_count  = 0;
  int    test_count = 0;
  string current_test = "";

  order_book dut (
    .clk, .rst_n,
    .in_valid, .in_event, .in_ready,
    .out_valid,
    .best_bid_px, .best_bid_qty,
    .best_ask_px, .best_ask_qty
  );

  // ── Reference model ─────────────────────────────────────────────────────────

  function automatic [QTY_BITS-1:0] ref_sat_add(
    input [QTY_BITS-1:0] lhs, rhs
  );
    logic [QTY_BITS:0] s;
    begin s = {1'b0,lhs} + {1'b0,rhs}; ref_sat_add = s[QTY_BITS] ? '1 : s[QTY_BITS-1:0]; end
  endfunction

  function automatic [QTY_BITS-1:0] ref_clamp_sub(
    input [QTY_BITS-1:0] lhs, rhs
  );
    begin ref_clamp_sub = (lhs >= rhs) ? lhs - rhs : '0; end
  endfunction

  function automatic [QTY_BITS-1:0] ref_apply(
    input [QTY_BITS-1:0] old_qty,
    input event_t        evt
  );
    begin
      unique case (evt.msg_type)
        MSG_ADD: ref_apply = ref_sat_add(old_qty, evt.qty);
        MSG_MOD: ref_apply = evt.qty;
        MSG_CXL: ref_apply = ref_clamp_sub(old_qty, evt.qty);
        MSG_TRD: ref_apply = ref_clamp_sub(old_qty, evt.qty);
        default: ref_apply = old_qty;
      endcase
    end
  endfunction

  function automatic void ref_update(input event_t evt);
    begin
      if (evt.side == BID)
        ref_bid[evt.price_idx] = ref_apply(ref_bid[evt.price_idx], evt);
      else
        ref_ask[evt.price_idx] = ref_apply(ref_ask[evt.price_idx], evt);
    end
  endfunction

  task automatic ref_best_bid(
    output logic [PRICE_BITS-1:0] px,
    output logic [QTY_BITS-1:0]   qty
  );
    logic found;
    begin
      px = '0; qty = '0; found = 1'b0;
      for (int i = LEVELS-1; i >= 0 && !found; i--)
        if (ref_bid[i] != '0) begin px = i[PRICE_BITS-1:0]; qty = ref_bid[i]; found = 1'b1; end
    end
  endtask

  task automatic ref_best_ask(
    output logic [PRICE_BITS-1:0] px,
    output logic [QTY_BITS-1:0]   qty
  );
    logic found;
    begin
      px = '0; qty = '0; found = 1'b0;
      for (int i = 0; i < LEVELS && !found; i++)
        if (ref_ask[i] != '0) begin px = i[PRICE_BITS-1:0]; qty = ref_ask[i]; found = 1'b1; end
    end
  endtask

  task automatic ref_init();
    for (int i = 0; i < LEVELS; i++) begin
      ref_bid[i] = '0; ref_ask[i] = '0;
    end
  endtask

  // ── Drive helper ─────────────────────────────────────────────────────────────

  task automatic drive_event(input event_t evt);
    begin
      @(negedge clk);
      in_event = evt; in_valid = 1'b1;
      @(negedge clk);
      in_valid = 1'b0; in_event = '0;
    end
  endtask

  // ── Scoreboard ──────────────────────────────────────────────────────────────
  // Flat parallel arrays; avoids struct-typedef compatibility issues in XSim.

  localparam int SB_DEPTH = 128;
  logic [PRICE_BITS-1:0] sb_bid_px  [0:SB_DEPTH-1];
  logic [QTY_BITS-1:0]   sb_bid_qty [0:SB_DEPTH-1];
  logic [PRICE_BITS-1:0] sb_ask_px  [0:SB_DEPTH-1];
  logic [QTY_BITS-1:0]   sb_ask_qty [0:SB_DEPTH-1];
  int sb_head = 0, sb_tail = 0;

  // Snapshot reference best state and push to queue.
  task automatic sb_push();
    logic [PRICE_BITS-1:0] bpx, apx;
    logic [QTY_BITS-1:0]   bqty, aqty;
    begin
      ref_best_bid(bpx, bqty);
      ref_best_ask(apx, aqty);
      sb_bid_px [sb_tail] = bpx;
      sb_bid_qty[sb_tail] = bqty;
      sb_ask_px [sb_tail] = apx;
      sb_ask_qty[sb_tail] = aqty;
      sb_tail = (sb_tail + 1) % SB_DEPTH;
    end
  endtask

  // Compare current DUT outputs against the head of the queue.
  // Call immediately after the posedge where the output is expected.
  task automatic sb_check(input string label);
    logic [PRICE_BITS-1:0] ebpx, eapx;
    logic [QTY_BITS-1:0]   ebqty, eaqty;
    begin
      #1;
      ebpx  = sb_bid_px [sb_head];
      ebqty = sb_bid_qty[sb_head];
      eapx  = sb_ask_px [sb_head];
      eaqty = sb_ask_qty[sb_head];
      sb_head = (sb_head + 1) % SB_DEPTH;
      test_count++;
      if (out_valid !== 1'b1) begin
        $display("FAIL [%0s] missing out_valid (%0s)", current_test, label);
        err_count++;
      end else if (best_bid_px !== ebpx || best_bid_qty !== ebqty ||
                   best_ask_px !== eapx || best_ask_qty !== eaqty) begin
        $display("FAIL [%0s] %0s", current_test, label);
        $display("  exp bid=%0d/0x%0h  ask=%0d/0x%0h", ebpx, ebqty, eapx, eaqty);
        $display("  got bid=%0d/0x%0h  ask=%0d/0x%0h",
                 best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
        err_count++;
      end else
        $display("PASS [%0s] %0s  bid=%0d/0x%0h  ask=%0d/0x%0h",
                 current_test, label, best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
    end
  endtask

  // ── send_and_check ──────────────────────────────────────────────────────────

  task automatic send_and_check(
    input msg_e                     t,
    input logic                     side,
    input logic [PRICE_BITS-1:0]    px,
    input logic [QTY_BITS-1:0]      qty,
    input string                    label = ""
  );
    logic [PRICE_BITS-1:0] exp_bid_px, exp_ask_px;
    logic [QTY_BITS-1:0]   exp_bid_qty, exp_ask_qty;
    event_t                evt;
    begin
      evt.msg_type  = t;
      evt.side      = side;
      evt.price_idx = px;
      evt.qty       = qty;
      evt.order_id  = '0;

      ref_update(evt);
      drive_event(evt);

      repeat (PIPE_CYCLES-1) begin
        @(posedge clk);
        #1;
        if (out_valid !== 1'b0) begin
          $display("FAIL [%0s] early out_valid before latency expired for %0s", current_test, label);
          err_count++;
        end
      end

      // At PIPE_CYCLES: verify the pipeline fired.
      @(posedge clk);
      #1;
      test_count++;
      if (out_valid !== 1'b1) begin
        $display("FAIL [%0s] missing out_valid for %0s", current_test, label);
        err_count++;
        @(posedge clk);  // consume extra cycle for timing alignment
      end else begin
        // Two extra cycles for slow-path (lost-best) to settle:
        //   cycle+1: bitmap→encoder resolves, mirror BRAM read issued.
        //   cycle+2: mirror BRAM data arrives, best_qty final.
        // Fast-path values are stable after cycle+1; the extra wait is harmless.
        repeat (2) @(posedge clk);
        #1;
        ref_best_bid(exp_bid_px, exp_bid_qty);
        ref_best_ask(exp_ask_px, exp_ask_qty);
        if (best_bid_px !== exp_bid_px || best_bid_qty !== exp_bid_qty ||
            best_ask_px !== exp_ask_px || best_ask_qty !== exp_ask_qty) begin
          $display("FAIL [%0s] %0s side=%s px=%0d qty=0x%0h",
                   current_test, label, (side == BID) ? "BID" : "ASK", px, qty);
          $display("  expected: bid=%0d/0x%0h ask=%0d/0x%0h",
                   exp_bid_px, exp_bid_qty, exp_ask_px, exp_ask_qty);
          $display("  got:      bid=%0d/0x%0h ask=%0d/0x%0h",
                   best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
          err_count++;
        end else if (label != "") begin
          $display("PASS [%0s] %0s bid=%0d/0x%0h ask=%0d/0x%0h",
                   current_test, label,
                   best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
        end
      end
    end
  endtask

  // ── Burst infrastructure ─────────────────────────────────────────────────────
  // Caller fills burst_buf[0..n-1] and calls ref_update+sb_push for each entry
  // before invoking run_burst. Driver and checker run in parallel via fork/join.

  event_t burst_buf [0:63];

  task automatic run_burst(input int n, input string tag);
    fork
      // Driver: push n events on consecutive cycles.
      begin
        @(negedge clk);
        for (int i = 0; i < n; i++) begin
          in_event = burst_buf[i];
          in_valid  = 1'b1;
          @(negedge clk);
        end
        in_valid = 1'b0;
        in_event = '0;
      end
      // Checker: first output appears PIPE_CYCLES edges after fork point.
      // Both threads see the same posedges; the driver's first @posedge is
      // edge P, so output for event 0 is at edge P+PIPE_CYCLES.
      // repeat(PIPE_CYCLES+1) from the fork point lands past edge P+PIPE_CYCLES. ✓
      begin
        repeat (PIPE_CYCLES + 1) @(posedge clk);
        for (int i = 0; i < n; i++) begin
          sb_check($sformatf("%0s[%0d]", tag, i));
          if (i < n-1) @(posedge clk);
        end
      end
    join
  endtask

  // ── Existing burst tests (preserved exactly) ──────────────────────────────────

  task automatic run_back_to_back_same_price();
    logic [PRICE_BITS-1:0] exp_bid_px, exp_ask_px;
    logic [QTY_BITS-1:0]   exp_bid_qty, exp_ask_qty;
    event_t evt;
    int pulse_count;
    begin
      current_test = "FWD_SAME_PX";
      $display("\n== Test: Back-to-back same price ==");

      evt = '{MSG_ADD, BID, 11'd500, 32'h100, '0};
      ref_update(evt);
      @(negedge clk);
      in_event = evt; in_valid = 1'b1; @(negedge clk);

      evt = '{MSG_ADD, BID, 11'd500, 32'h200, '0};
      ref_update(evt);
      in_event = evt; @(negedge clk);
      in_valid = 1'b0; in_event = '0;

      pulse_count = 0;
      repeat (PIPE_CYCLES + 2) begin
        @(posedge clk);
        if (out_valid) pulse_count++;
      end

      ref_best_bid(exp_bid_px, exp_bid_qty);
      ref_best_ask(exp_ask_px, exp_ask_qty);

      test_count++;
      if (pulse_count != 2) begin
        $display("FAIL [%0s] expected 2 out_valid pulses, got %0d", current_test, pulse_count);
        err_count++;
      end else if (best_bid_px !== exp_bid_px || best_bid_qty !== exp_bid_qty ||
                   best_ask_px !== exp_ask_px || best_ask_qty !== exp_ask_qty) begin
        $display("FAIL [%0s] final state mismatch after same-price burst", current_test);
        err_count++;
      end else begin
        $display("PASS [%0s] final bid=%0d/0x%0h", current_test, best_bid_px, best_bid_qty);
      end
    end
  endtask

  task automatic run_back_to_back_diff_price();
    logic [PRICE_BITS-1:0] exp_bid_px, exp_ask_px;
    logic [QTY_BITS-1:0]   exp_bid_qty, exp_ask_qty;
    event_t evt;
    int pulse_count;
    begin
      current_test = "FWD_DIFF_PX";
      $display("\n== Test: Back-to-back different prices ==");

      evt = '{MSG_ADD, BID, 11'd600, 32'h400, '0};
      ref_update(evt);
      @(negedge clk);
      in_event = evt; in_valid = 1'b1; @(negedge clk);

      evt = '{MSG_ADD, BID, 11'd601, 32'h500, '0};
      ref_update(evt);
      in_event = evt; @(negedge clk);
      in_valid = 1'b0; in_event = '0;

      pulse_count = 0;
      repeat (PIPE_CYCLES + 2) begin
        @(posedge clk);
        if (out_valid) pulse_count++;
      end

      ref_best_bid(exp_bid_px, exp_bid_qty);
      ref_best_ask(exp_ask_px, exp_ask_qty);

      test_count++;
      if (pulse_count != 2) begin
        $display("FAIL [%0s] expected 2 out_valid pulses, got %0d", current_test, pulse_count);
        err_count++;
      end else if (best_bid_px !== exp_bid_px || best_bid_qty !== exp_bid_qty ||
                   best_ask_px !== exp_ask_px || best_ask_qty !== exp_ask_qty) begin
        $display("FAIL [%0s] final state mismatch after different-price burst", current_test);
        err_count++;
      end else begin
        $display("PASS [%0s] final bid=%0d/0x%0h", current_test, best_bid_px, best_bid_qty);
      end
    end
  endtask

  task automatic run_random_sequence(input int n_ops);
    msg_e t;
    logic side;
    logic [PRICE_BITS-1:0] px;
    logic [QTY_BITS-1:0] qty;
    begin
      current_test = "RANDOM";
      $display("\n== Test: Random directed sequence ==");
      for (int i = 0; i < n_ops; i++) begin
        t    = msg_e'($urandom_range(0, 3));
        side = logic'($urandom_range(0, 1));
        px   = PRICE_BITS'($urandom_range(0, 63));
        qty  = QTY_BITS'($urandom_range(1, 16'h03ff));
        send_and_check(t, side, px, qty, $sformatf("rand[%0d]", i));
      end
    end
  endtask

  // ── New tests ────────────────────────────────────────────────────────────────

  // PATH2_FWD: 1-cycle gap between two events at the same price.
  // Forces Path 2 (last_valid) forwarding: A commits into S1, last_valid fires
  // at the posedge A exits S1, B enters S0 at that same posedge, then B reads
  // last_new_qty as its old_qty rather than the (stale) BRAM value.
  //
  // Negedge-driven timing (no posedge races):
  //   N0: A driven high
  //   N1: A driven low  → posedge P1 (between N0..N1) captures A in S0
  //   N2: idle          → posedge P2 (N1..N2) puts A in S1
  //                      posedge P3 (N2..N3) exits A from S1, last_valid=1
  //   N2: B driven high → posedge P3 captures B in S0 (in_valid high before P3)
  //   N3: B driven low
  //   → posedge P4 puts B in S1, Path 2 gives old_qty=A's result
  task automatic run_path2_fwd();
    event_t evtA, evtB;
    begin
      current_test = "PATH2_FWD";
      $display("\n== Test: 1-cycle-gap same price (Path-2 last_valid forwarding) ==");

      evtA = '{MSG_ADD, BID, 11'd800, 32'h100, '0};
      ref_update(evtA);
      @(negedge clk);
      in_event = evtA; in_valid = 1'b1; @(negedge clk);
      in_valid = 1'b0; in_event = '0;
      // posedge between the two negedges above captured A in S0.
      // Next posedge: A in S1. Posedge after that: A exits S1, last_valid fires.

      @(negedge clk);  // one idle negedge — A commits through S1 this interval

      // Drive B immediately after this negedge so in_valid=1 before the next
      // posedge (where A exits S1 and B simultaneously enters S0).
      evtB = '{MSG_ADD, BID, 11'd800, 32'h200, '0};
      ref_update(evtB);
      sb_push();
      in_event = evtB; in_valid = 1'b1; @(negedge clk);
      in_valid = 1'b0; in_event = '0;

      // Next posedge: B in S1, old_qty forwarded from last_valid = A's 0x100.
      // s1_new_qty = 0x100 + 0x200 = 0x300.
      repeat (PIPE_CYCLES) @(posedge clk);
      sb_check("path2 fwd bid@800 = 0x300");
    end
  endtask

  // BURST3_SAME_PX: three consecutive events at the same price.
  // Tests that Path-1 (s1_new_qty) forwarding holds across multiple back-to-back
  // events without accumulation error.
  task automatic run_3in_a_row();
    begin
      current_test = "BURST3_SAME_PX";
      $display("\n== Test: 3-in-a-row same price (sustained Path-1) ==");

      burst_buf[0] = '{MSG_ADD, BID, 11'd400, 32'h100, '0};
      burst_buf[1] = '{MSG_ADD, BID, 11'd400, 32'h200, '0};
      burst_buf[2] = '{MSG_ADD, BID, 11'd400, 32'h400, '0};
      for (int i = 0; i < 3; i++) begin
        ref_update(burst_buf[i]);
        sb_push();
      end
      run_burst(3, "same3");
    end
  endtask

  // BURST_DIFF_PX: 8 events at distinct prices with zero idle cycles.
  // Verifies sustained pipeline throughput and correct best tracking under load.
  task automatic run_burst_diff_px();
    begin
      current_test = "BURST_DIFF_PX";
      $display("\n== Test: 8-event burst, distinct prices ==");

      for (int i = 0; i < 8; i++) begin
        burst_buf[i] = '{MSG_ADD, BID, PRICE_BITS'(700 + i),
                         QTY_BITS'(32'h50 * (i + 1)), '0};
        ref_update(burst_buf[i]);
        sb_push();
      end
      run_burst(8, "burst8");
    end
  endtask

  // LOST_BEST_EXACT: three bid levels; cancel the highest one by one and verify
  // the priority encoder selects the correct next level each time (not just any
  // non-zero level).
  task automatic run_lost_best_candidates();
    begin
      current_test = "LOST_BEST_EXACT";
      $display("\n== Test: Lost-best selects correct candidate ==");
      send_and_check(MSG_ADD, BID, 11'd10, 32'h100, "seed bid @10");
      send_and_check(MSG_ADD, BID, 11'd20, 32'h200, "seed bid @20");
      send_and_check(MSG_ADD, BID, 11'd30, 32'h300, "seed bid @30 (best)");
      // CXL @30: new best must be @20, not @10
      send_and_check(MSG_CXL, BID, 11'd30, 32'hFFFF, "cxl bid @30 -> best=20");
      // CXL @20: new best must be @10
      send_and_check(MSG_CXL, BID, 11'd20, 32'hFFFF, "cxl bid @20 -> best=10");
    end
  endtask

  // LOST_BEST_CASCADE: cancel the best ask repeatedly, driving the slow path
  // (bitmap priority encoder) multiple times in succession.
  task automatic run_sequential_lost_best();
    begin
      current_test = "LOST_BEST_CASCADE";
      $display("\n== Test: Sequential lost-best cascade (ask side) ==");
      send_and_check(MSG_ADD, ASK, 11'd50, 32'h100, "seed ask @50");
      send_and_check(MSG_ADD, ASK, 11'd60, 32'h200, "seed ask @60");
      send_and_check(MSG_ADD, ASK, 11'd70, 32'h300, "seed ask @70");
      send_and_check(MSG_ADD, ASK, 11'd80, 32'h400, "seed ask @80");
      send_and_check(MSG_CXL, ASK, 11'd50, 32'hFFFF, "cxl ask @50 -> 60 best");
      send_and_check(MSG_CXL, ASK, 11'd60, 32'hFFFF, "cxl ask @60 -> 70 best");
      send_and_check(MSG_CXL, ASK, 11'd70, 32'hFFFF, "cxl ask @70 -> 80 best");
      send_and_check(MSG_CXL, ASK, 11'd80, 32'hFFFF, "cxl ask @80 -> empty");
    end
  endtask

  // PX_BOUNDARY: exercise price indices 0 and LEVELS-1 (2047).
  // The priority encoders iterate from these endpoints; off-by-one bugs here
  // would be invisible with prices in the middle range.
  task automatic run_price_boundary();
    begin
      current_test = "PX_BOUNDARY";
      $display("\n== Test: Price boundary indices (0 and 2047) ==");
      send_and_check(MSG_ADD, BID, 11'd0,    32'h77, "bid @0 (min)");
      send_and_check(MSG_ADD, ASK, 11'd2047, 32'h88, "ask @2047 (max)");
      send_and_check(MSG_CXL, BID, 11'd0,    32'hFF, "cxl bid @0 -> empty");
      send_and_check(MSG_CXL, ASK, 11'd2047, 32'hFF, "cxl ask @2047 -> empty");
    end
  endtask

  // MOD_ZERO_RECOVERY: MOD a level to zero (triggering the slow/lost-best path),
  // then ADD to re-establish it.  Verifies the bitmap correctly re-sets the bit.
  task automatic run_mod_zero_recovery();
    begin
      current_test = "MOD_ZERO_RECOV";
      $display("\n== Test: MOD to zero then ADD recovery ==");
      send_and_check(MSG_ADD, BID, 11'd300, 32'h500, "add bid @300");
      send_and_check(MSG_MOD, BID, 11'd300, 32'h0,   "mod bid @300 -> 0");
      send_and_check(MSG_ADD, BID, 11'd300, 32'h200, "re-add bid @300");
      send_and_check(MSG_ADD, ASK, 11'd350, 32'h400, "add ask @350");
      send_and_check(MSG_MOD, ASK, 11'd350, 32'h0,   "mod ask @350 -> 0");
      send_and_check(MSG_ADD, ASK, 11'd350, 32'h100, "re-add ask @350");
    end
  endtask

  // RESET_MID: assert rst_n partway through a run, then verify the DUT starts
  // fresh.  The ref model is also re-initialised to match.
  task automatic run_reset_mid_sim();
    begin
      current_test = "RESET_MID";
      $display("\n== Test: Mid-simulation reset ==");
      send_and_check(MSG_ADD, BID, 11'd900, 32'h1000, "pre-reset bid");
      send_and_check(MSG_ADD, ASK, 11'd910, 32'h2000, "pre-reset ask");

      rst_n = 1'b0;
      repeat (4) @(posedge clk);
      rst_n = 1'b1;
      @(posedge in_ready);  // wait for post-reset BRAM flush to complete

      ref_init();
      sb_head = sb_tail;  // flush any stale scoreboard entries

      send_and_check(MSG_ADD, BID, 11'd100, 32'hABC, "post-reset bid");
      send_and_check(MSG_ADD, ASK, 11'd200, 32'hDEF, "post-reset ask");
    end
  endtask

  // RANDOM_WIDE: like RANDOM but uses the full 0-2047 price range so the bitmap
  // priority encoder is exercised beyond index 63.
  task automatic run_random_wide(input int n_ops);
    msg_e t;
    logic side;
    logic [PRICE_BITS-1:0] px;
    logic [QTY_BITS-1:0] qty;
    begin
      current_test = "RANDOM_WIDE";
      $display("\n== Test: Random wide price range (0-%0d) ==", LEVELS-1);
      for (int i = 0; i < n_ops; i++) begin
        t    = msg_e'($urandom_range(0, 3));
        side = logic'($urandom_range(0, 1));
        px   = PRICE_BITS'($urandom_range(0, LEVELS-1));
        qty  = QTY_BITS'($urandom_range(1, 32'h0FFF));
        send_and_check(t, side, px, qty, $sformatf("wide[%0d]", i));
      end
    end
  endtask

  // ── Main sequence ─────────────────────────────────────────────────────────────

  initial begin
    $dumpfile("waves.vcd");
    $dumpvars(0, tb_order_book);

    ref_init();
    in_valid = 1'b0;
    in_event = '0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    @(posedge in_ready);  // wait for post-reset BRAM flush to complete

    // ── Existing directed tests ────────────────────────────────────────────────

    current_test = "ADD_BID";
    $display("\n== Test: Basic ADD on bid side ==");
    for (int i = 0; i < 8; i++)
      send_and_check(MSG_ADD, BID, i[PRICE_BITS-1:0], 32'h100 + i,
                     $sformatf("add bid @%0d", i));

    current_test = "ADD_ASK";
    $display("\n== Test: Basic ADD on ask side ==");
    for (int i = 20; i < 28; i++)
      send_and_check(MSG_ADD, ASK, i[PRICE_BITS-1:0], 32'h200 + i,
                     $sformatf("add ask @%0d", i));

    current_test = "ACCUM";
    $display("\n== Test: Accumulation ==");
    send_and_check(MSG_ADD, BID, 11'd5,  32'hAA, "accum bid @5");
    send_and_check(MSG_ADD, ASK, 11'd20, 32'hBB, "accum ask @20");

    current_test = "MOD_REPLACE";
    $display("\n== Test: MOD replaces quantity ==");
    send_and_check(MSG_MOD, BID, 11'd3,  32'h50,  "mod bid @3 -> 0x50");
    send_and_check(MSG_MOD, ASK, 11'd22, 32'h30,  "mod ask @22 -> 0x30");

    current_test = "CXL_PARTIAL";
    $display("\n== Test: Partial cancel ==");
    send_and_check(MSG_CXL, BID, 11'd5,  32'h50,  "cxl bid @5 partial");
    send_and_check(MSG_CXL, ASK, 11'd25, 32'h80,  "cxl ask @25 partial");

    current_test = "CXL_FULL";
    $display("\n== Test: Full cancel shifts best ==");
    send_and_check(MSG_CXL, BID, 11'd7,  32'hFFF,   "cxl bid @7 full");
    send_and_check(MSG_CXL, ASK, 11'd20, 32'hFFFFF, "cxl ask @20 full");

    current_test = "TRD";
    $display("\n== Test: Trade reduces quantity ==");
    send_and_check(MSG_TRD, BID, 11'd6,  32'h10, "trd bid @6");
    send_and_check(MSG_TRD, ASK, 11'd21, 32'h10, "trd ask @21");

    current_test = "TRD_CLAMP";
    $display("\n== Test: Trade clamps to zero ==");
    send_and_check(MSG_TRD, BID, 11'd0, 32'hFFFFF, "trd bid @0 clamp");

    current_test = "SATURATE";
    $display("\n== Test: Saturating add ==");
    send_and_check(MSG_MOD, BID, 11'd42, 32'hFFFF_FFF0, "seed bid @42");
    send_and_check(MSG_ADD, BID, 11'd42, 32'h40,        "saturate bid @42");

    current_test = "INTERLEAVE";
    $display("\n== Test: Interleaved bid/ask ==");
    send_and_check(MSG_ADD, BID, 11'd100, 32'h999, "bid @100");
    send_and_check(MSG_ADD, ASK, 11'd200, 32'h888, "ask @200");
    send_and_check(MSG_ADD, BID, 11'd101, 32'h777, "bid @101");
    send_and_check(MSG_ADD, ASK, 11'd199, 32'h666, "ask @199");
    send_and_check(MSG_CXL, BID, 11'd101, 32'hFFF, "cxl bid @101");
    send_and_check(MSG_CXL, ASK, 11'd199, 32'hFFF, "cxl ask @199");

    run_back_to_back_same_price();
    run_back_to_back_diff_price();
    run_random_sequence(24);

    // ── New tests ──────────────────────────────────────────────────────────────

    run_path2_fwd();
    run_3in_a_row();
    run_burst_diff_px();
    run_lost_best_candidates();
    run_sequential_lost_best();
    run_price_boundary();
    run_mod_zero_recovery();
    run_reset_mid_sim();
    run_random_wide(32);

    repeat (6) @(posedge clk);
    $display("\n==================================");
    $display("  Tests: %0d  |  Errors: %0d", test_count, err_count);
    if (err_count == 0)
      $display("  *** PASS ***");
    else
      $display("  *** FAIL ***");
    $display("==================================\n");
    $finish;
  end
endmodule
