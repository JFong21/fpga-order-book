`timescale 1ns/1ps
module bram_2p #(
  parameter AW = 11,                // 2^11 = 2048 entries
  parameter DW = 32,
  parameter DEBUG = 1 // Set to 1 to enable waveform dumping
)(
  input  logic             clk,
  // Port A
  input  logic             a_we,
  input  logic [AW-1:0]    a_addr,
  input  logic [DW-1:0]    a_wdata,
  output logic [DW-1:0]    a_rdata,
  // Port B
  input  logic             b_we,
  input  logic [AW-1:0]    b_addr,
  input  logic [DW-1:0]    b_wdata,
  output logic [DW-1:0]    b_rdata
);
  logic [DW-1:0] mem [0:(1 << AW)-1];

  initial begin
    for (int i = 0; i < (1 << AW); i++) mem[i] = '0;
  end

  always_ff @(posedge clk) begin
    if (a_we) mem[a_addr] <= a_wdata;
    a_rdata <= mem[a_addr];
  end

  always_ff @(posedge clk) begin
    if (b_we) mem[b_addr] <= b_wdata;
    b_rdata <= mem[b_addr];
  end

  initial begin
    `ifdef DEBUG
      $display("BRAM_2P: Waveform dumping enabled.");
      $dumpfile("waves.vcd");
      // Explicitly dump the first 16 addresses of the memory
      for (int i = 0; i < 16; i++) begin
        $dumpvars(0, mem[i]); // Dump each memory index explicitly
      end
    `endif
  end
  // Read-first: a read of the address the other port writes on the same edge
  // returns the old contents. best_side's mirror depends on this.
endmodule
