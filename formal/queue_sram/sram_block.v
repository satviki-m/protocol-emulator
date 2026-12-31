// The IHP SRAM block for the proof, from the operation table of its data sheet (as test/sram_model.v): with A_MEN,
// A_WEN writes the bits set in A_BM, and A_REN puts the word on A_DOUT at the clock edge, where it stays until the next
// read. Only one word (`at`, chosen by the proof) is stored; a read of any other word gives anything.
`default_nettype none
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
  (* keep *) wire [9:0]       at;          // the word it stores: set by the proof's script
  (* anyseq *)   wire [15:0] anything;
  reg  [15:0] word;
  wire [15:0] written = (word & ~A_BM) | (A_DIN & A_BM);
  always @* assert (A_DLY == 1'b1 && !A_BIST_EN && !A_BIST_MEN);        // tied off as the data sheet wants
  always @(posedge A_CLK) begin
    if (A_MEN && A_WEN && A_ADDR == at) word <= written;
    if (A_MEN && A_REN) A_DOUT <= (A_ADDR == at) ? (A_WEN ? written : word) : anything;   // with a write: the new word
  end
  wire _unused = &{A_BIST_CLK, A_BIST_WEN, A_BIST_REN, A_BIST_ADDR, A_BIST_DIN, A_BIST_BM, 1'b0};
endmodule
