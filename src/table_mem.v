// table_mem: the state table of one engine, NS words of W bits, kept in flip-flops.
// The whole table is presented to the engine as one flat bus (word i at bits [i*W +: W]); writes are one word at a time.
// (A flop array is the simplest and largest choice; latches or an SRAM macro are the area-saving alternatives.)
`default_nettype none
module table_mem #(
    parameter NS = 16,
    parameter W  = 51,
    parameter AB = 4                        // address bits, NS = 2^AB
) (
    input  wire            clk,
    input  wire            we,
    input  wire [AB-1:0]   waddr,
    input  wire [W-1:0]    wdata,
    output wire [NS*W-1:0] tbl
);
  reg [W-1:0] words [0:NS-1];

  always @(posedge clk)
    if (we) words[waddr] <= wdata;

  genvar i;
  generate
    for (i = 0; i < NS; i = i + 1) begin : flat
      assign tbl[i*W +: W] = words[i];
    end
  endgenerate
endmodule
