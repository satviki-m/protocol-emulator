// Simulation model of the IHP SRAM block, for the Verilog and the gate-level tests: the operation table of its data
// sheet (enable, write with a bit mask, read into an output register, both at once: the new word is read).
// The self-test port is not modelled, and the block complains when A_DLY or A_BIST_EN is not tied off.
`default_nettype none
`timescale 1ns / 1ps
module RM_IHPSG13_1P_1024x16_c2_bm_bist (
    input  wire        A_CLK,
    input  wire        A_MEN,
    input  wire        A_WEN,
    input  wire        A_REN,
    input  wire [9:0]  A_ADDR,
    input  wire [15:0] A_DIN,
    input  wire        A_DLY,
    output reg  [15:0] A_DOUT,
    input  wire [15:0] A_BM,
    input  wire        A_BIST_CLK,
    input  wire        A_BIST_EN,
    input  wire        A_BIST_MEN,
    input  wire        A_BIST_WEN,
    input  wire        A_BIST_REN,
    input  wire [9:0]  A_BIST_ADDR,
    input  wire [15:0] A_BIST_DIN,
    input  wire [15:0] A_BIST_BM
);
  reg  [15:0] memory [0:1023];
  wire [15:0] written = (memory[A_ADDR] & ~A_BM) | (A_DIN & A_BM);
  always @(posedge A_CLK) begin
    if (A_DLY !== 1'b1 || A_BIST_EN !== 1'b0) begin
      $display("SRAM: A_DLY must be 1 and A_BIST_EN 0");
      $finish;
    end
    if (A_MEN && A_WEN) memory[A_ADDR] <= written;
    if (A_MEN && A_REN) A_DOUT <= A_WEN ? written : memory[A_ADDR];
  end
endmodule
