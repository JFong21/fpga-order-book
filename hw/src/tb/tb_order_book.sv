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
    .clk,
    .rst_n,
    .in_valid,
    .in_event,
    .in_ready,
    .out_valid,
    .best_bid_px,
    .best_bid_qty,
    .best_ask_px,
    .best_ask_qty
  );

  function automatic [QTY_BITS-1:0] ref_sat_add(
    input [QTY_BITS-1:0] lhs,
    input [QTY_BITS-1:0] rhs
  );
    logic [QTY_BITS:0] sum_ext;
    begin
      sum_ext = {1'b0, lhs} + {1'b0, rhs};
      if (sum_ext[QTY_BITS]) begin
        ref_sat_add = '1;
      end else begin
        ref_sat_add = sum_ext[QTY_BITS-1:0];
      end
    end
  endfunction

  function automatic [QTY_BITS-1:0] ref_clamp_sub(
    input [QTY_BITS-1:0] lhs,
    input [QTY_BITS-1:0] rhs
  );
    begin
      if (lhs >= rhs) begin
        ref_clamp_sub = lhs - rhs;
      end else begin
        ref_clamp_sub = '0;
      end
    end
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
      if (evt.side == BID) begin
        ref_bid[evt.price_idx] = ref_apply(ref_bid[evt.price_idx], evt);
      end else begin
        ref_ask[evt.price_idx] = ref_apply(ref_ask[evt.price_idx], evt);
      end
    end
  endfunction

  task automatic ref_best_bid(
    output logic [PRICE_BITS-1:0] px,
    output logic [QTY_BITS-1:0]   qty
  );
    logic found;
    begin
      px    = '0;
      qty   = '0;
      found = 1'b0;
      for (int i = LEVELS-1; i >= 0 && !found; i--) begin
        if (ref_bid[i] != '0) begin
          px    = i[PRICE_BITS-1:0];
          qty   = ref_bid[i];
          found = 1'b1;
        end
      end
    end
  endtask

  task automatic ref_best_ask(
    output logic [PRICE_BITS-1:0] px,
    output logic [QTY_BITS-1:0]   qty
  );
    logic found;
    begin
      px    = '0;
      qty   = '0;
      found = 1'b0;
      for (int i = 0; i < LEVELS && !found; i++) begin
        if (ref_ask[i] != '0) begin
          px    = i[PRICE_BITS-1:0];
          qty   = ref_ask[i];
          found = 1'b1;
        end
      end
    end
  endtask

  task automatic ref_init();
    begin
      for (int i = 0; i < LEVELS; i++) begin
        ref_bid[i] = '0;
        ref_ask[i] = '0;
      end
    end
  endtask

  task automatic drive_event(input event_t evt);
    begin
      in_event = evt;
      in_valid = 1'b1;
      @(posedge clk);
      in_valid = 1'b0;
      in_event = '0;
    end
  endtask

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
        if (out_valid !== 1'b0) begin
          $display("FAIL [%0s] early out_valid before latency expired for %0s", current_test, label);
          err_count++;
        end
      end

      @(posedge clk);
      ref_best_bid(exp_bid_px, exp_bid_qty);
      ref_best_ask(exp_ask_px, exp_ask_qty);

      test_count++;
      if (out_valid !== 1'b1) begin
        $display("FAIL [%0s] missing out_valid for %0s", current_test, label);
        err_count++;
      end else if (best_bid_px !== exp_bid_px || best_bid_qty !== exp_bid_qty ||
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
  endtask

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
      in_event = evt;
      in_valid = 1'b1;
      @(posedge clk);

      evt = '{MSG_ADD, BID, 11'd500, 32'h200, '0};
      ref_update(evt);
      in_event = evt;
      @(posedge clk);
      in_valid = 1'b0;
      in_event = '0;

      pulse_count = 0;
      repeat (PIPE_CYCLES + 2) begin
        @(posedge clk);
        if (out_valid) begin
          pulse_count++;
        end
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
      in_event = evt;
      in_valid = 1'b1;
      @(posedge clk);

      evt = '{MSG_ADD, BID, 11'd601, 32'h500, '0};
      ref_update(evt);
      in_event = evt;
      @(posedge clk);
      in_valid = 1'b0;
      in_event = '0;

      pulse_count = 0;
      repeat (PIPE_CYCLES + 2) begin
        @(posedge clk);
        if (out_valid) begin
          pulse_count++;
        end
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

  initial begin
    $dumpfile("waves.vcd");
    $dumpvars(0, tb_order_book);

    ref_init();
    in_valid = 1'b0;
    in_event = '0;

    repeat (5) @(posedge clk);
    rst_n = 1'b1;
    @(posedge clk);

    current_test = "ADD_BID";
    $display("\n== Test: Basic ADD on bid side ==");
    for (int i = 0; i < 8; i++) begin
      send_and_check(MSG_ADD, BID, i[PRICE_BITS-1:0], 32'h100 + i,
                     $sformatf("add bid @%0d", i));
    end

    current_test = "ADD_ASK";
    $display("\n== Test: Basic ADD on ask side ==");
    for (int i = 20; i < 28; i++) begin
      send_and_check(MSG_ADD, ASK, i[PRICE_BITS-1:0], 32'h200 + i,
                     $sformatf("add ask @%0d", i));
    end

    current_test = "ACCUM";
    $display("\n== Test: Accumulation ==");
    send_and_check(MSG_ADD, BID, 11'd5, 32'hAA, "accum bid @5");
    send_and_check(MSG_ADD, ASK, 11'd20, 32'hBB, "accum ask @20");

    current_test = "MOD_REPLACE";
    $display("\n== Test: MOD replaces quantity ==");
    send_and_check(MSG_MOD, BID, 11'd3, 32'h50, "mod bid @3 -> 0x50");
    send_and_check(MSG_MOD, ASK, 11'd22, 32'h30, "mod ask @22 -> 0x30");

    current_test = "CXL_PARTIAL";
    $display("\n== Test: Partial cancel ==");
    send_and_check(MSG_CXL, BID, 11'd5, 32'h50, "cxl bid @5 partial");
    send_and_check(MSG_CXL, ASK, 11'd25, 32'h80, "cxl ask @25 partial");

    current_test = "CXL_FULL";
    $display("\n== Test: Full cancel shifts best ==");
    send_and_check(MSG_CXL, BID, 11'd7, 32'hFFF, "cxl bid @7 full");
    send_and_check(MSG_CXL, ASK, 11'd20, 32'hFFFFF, "cxl ask @20 full");

    current_test = "TRD";
    $display("\n== Test: Trade reduces quantity ==");
    send_and_check(MSG_TRD, BID, 11'd6, 32'h10, "trd bid @6");
    send_and_check(MSG_TRD, ASK, 11'd21, 32'h10, "trd ask @21");

    current_test = "TRD_CLAMP";
    $display("\n== Test: Trade clamps to zero ==");
    send_and_check(MSG_TRD, BID, 11'd0, 32'hFFFFF, "trd bid @0 clamp");

    current_test = "SATURATE";
    $display("\n== Test: Saturating add ==");
    send_and_check(MSG_MOD, BID, 11'd42, 32'hFFFF_FFF0, "seed bid @42");
    send_and_check(MSG_ADD, BID, 11'd42, 32'h40, "saturate bid @42");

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

    repeat (6) @(posedge clk);
    $display("\n==================================");
    $display("  Tests: %0d  |  Errors: %0d", test_count, err_count);
    if (err_count == 0) begin
      $display("  *** PASS ***");
    end else begin
      $display("  *** FAIL ***");
    end
    $display("==================================\n");
    $finish;
  end
endmodule
