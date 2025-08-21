`timescale 1ns/1ps
import order_book_pkg::*;

module tb_order_book;
  // clock & reset
  logic clk = 0; always #5 clk = ~clk; // 100 MHz
  logic rst_n = 0;

  // DUT I/O
  logic    in_valid;
  event_t  in_event;
  logic    in_ready;

  logic                        out_valid;
  logic [PRICE_BITS-1:0]       best_bid_px, best_ask_px;
  logic [31:0]                 best_bid_qty, best_ask_qty;

  order_book dut (
    .clk, .rst_n,
    .in_valid, .in_event, .in_ready,
    .out_valid, .best_bid_px, .best_bid_qty, .best_ask_px, .best_ask_qty
  );

  // simple tasks to drive events
  task send_event(input msg_e t, input logic side,
                  input logic [PRICE_BITS-1:0] px,
                  input logic [31:0] qty);
    begin
      in_event.msg_type  = t;
      in_event.side      = side;
      in_event.price_idx = px;
      in_event.qty       = qty;
      in_event.order_id  = '0;
      in_valid = 1'b1;
      @(posedge clk);
      in_valid = 1'b0;
    end
  endtask

  initial begin
    $dumpfile("waves.vcd"); $dumpvars(0, tb_order_book);

    // reset
    repeat (5) @(posedge clk);
    rst_n = 1;
    @(posedge clk);

    for (integer i = 0; i < 16; i++) begin
      send_event(MSG_ADD, BID, i, 32'h500 + i);
      repeat (PIPE_CYCLES) @(posedge clk);
      $display("best_bid_px=%0d qty=%0d | best_ask_px=%0d qty=%0d",
        best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
    end
    for (integer i = 0; i < 16; i++) begin
      send_event(MSG_ADD, BID, i, 32'h400 + i);
      repeat (PIPE_CYCLES) @(posedge clk);
      $display("best_bid_px=%0d qty=%0d | best_ask_px=%0d qty=%0d",
        best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);
    end

    // a few demo events (just to see signals change)
    // send_event(MSG_ADD, BID, 16'd12, 32'h500);
    // repeat (PIPE_CYCLES) @(posedge clk);
    // $display("best_bid_px=%0d qty=%0d | best_ask_px=%0d qty=%0d",
    //   best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);

    // send_event(MSG_ADD, ASK, 16'd11, 32'h400);
    // repeat (PIPE_CYCLES) @(posedge clk);
    // $display("best_bid_px=%0d qty=%0d | best_ask_px=%0d qty=%0d",
    //   best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);


    // send_event(MSG_MOD, ASK, 16'd1, 32'h123); // modify existing bid
    // repeat (PIPE_CYCLES) @(posedge clk);
    // $display("best_bid_px=%0d qty=%0d | best_ask_px=%0d qty=%0d",
    //   best_bid_px, best_bid_qty, best_ask_px, best_ask_qty);

      // TODO: Send events to test BRAM implementation on several addresses
    // end sim
    repeat (10) @(posedge clk);
    $finish;
  end
endmodule
