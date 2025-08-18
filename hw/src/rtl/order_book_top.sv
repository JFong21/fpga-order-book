`timescale 1ns/1ps
import order_book_pkg::*;

module order_book_top #(
  parameter int PRICE_BITS   = 16,
  parameter int QTY_BITS     = 32,
  parameter int LEVELS       = 2048,   // price ladder depth per side
  parameter int PIPE_CYCLES  = 2,      // fixed cycles from accept->out_valid
  parameter int SYM_BITS     = 12      // symbol namespace (up to 4096 symbols)
)(
  input  logic                        clk,
  input  logic                        rst_n,

  // Ingress (from feed decoder / ITCH-lite)
  input  logic                        in_valid,
  output logic                        in_ready,        // keep high if you can
  input  event_t                      in_event,
  input  logic [SYM_BITS-1:0]         in_symbol,       // symbol id
  input  logic [63:0]                 in_ts_ns,        // ingress timestamp
  input  logic [31:0]                 in_seq,          // sequence number

  // Egress (to strategy/risk)
  output logic                        out_valid,
  output logic [SYM_BITS-1:0]         out_symbol,      // same as in_symbol
  output logic [PRICE_BITS-1:0]       best_bid_px,
  output logic [QTY_BITS-1:0]         best_bid_qty,
  output logic [PRICE_BITS-1:0]       best_ask_px,
  output logic [QTY_BITS-1:0]         best_ask_qty,
  output logic [63:0]                 out_ts_ns,       // timestamp after book
  output logic [31:0]                 out_seq,         // pass-through seq

  // Optional backpressure (to drop gracefully if downstream stalls)
  input  logic                        out_ready,       // tie high if unused

  // Control/Status (AXI4-Lite or simple CSR)
  input  logic                        csr_en,          // chip-select
  input  logic                        csr_we,
  input  logic [7:0]                  csr_addr,
  input  logic [31:0]                 csr_wdata,
  output logic [31:0]                 csr_rdata,

  // Telemetry / counters (fire-and-forget AXIS or CSR-mapped)
  output logic [31:0]                 stat_events_accepted,
  output logic [31:0]                 stat_events_dropped,
  output logic [31:0]                 stat_best_flip_cnt
);
endmodule
