`timescale 1ns/1ps
package order_book_pkg;
  // Message encoding
  typedef enum logic [1:0] {
    MSG_ADD = 2'b00,
    MSG_MOD = 2'b01,
    MSG_CXL = 2'b10,
    MSG_TRD = 2'b11
  } msg_e;

  localparam logic BID = 1'b0;
  localparam logic ASK = 1'b1;

  // Shared defaults for the current single-symbol L2 core.
  parameter int PRICE_BITS  = $clog2(2048); // 11 bits for price index
  parameter int QTY_BITS    = 32;
  parameter int LEVELS      = 2048;
  parameter int PIPE_CYCLES = 5; // accept edge to out_valid

  typedef struct packed {
    msg_e                      msg_type;
    logic                      side;
    logic [PRICE_BITS-1:0]     price_idx;
    logic [QTY_BITS-1:0]       qty;
    logic [31:0]               order_id; // reserved L3
  } event_t;
endpackage
