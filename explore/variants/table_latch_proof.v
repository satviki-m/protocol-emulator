// Proof: table_mem_latch behaves like a flip-flop table that takes wdata one cycle after `we`, given that wdata is
// stable in that cycle (as the host staging register is).
`default_nettype none
module latch (input wire G, input wire D, output reg Q);
  always @* if (G) Q = D;
endmodule

module table_latch_proof #(parameter NS = 4, parameter W = 3, parameter AB = 2) (
    input wire clk, input wire we, input wire [AB-1:0] waddr, input wire [W-1:0] wdata);
  wire [NS*W-1:0] tbl;
  table_mem #(.NS(NS), .W(W), .AB(AB)) dut (.clk(clk), .we(we), .waddr(waddr), .wdata(wdata), .tbl(tbl));
  reg we_q = 0; reg [AB-1:0] a_q = 0;
  reg [W-1:0] ref_words [0:NS-1];
  reg [NS-1:0] written = 0;                    // words never written hold unknown power-up values
  integer i;
  always @(posedge clk) begin
    we_q <= we; a_q <= waddr;
    if (we_q) begin ref_words[a_q] <= wdata; written[a_q] <= 1'b1; end
  end
  initial assume (!we);
  genvar k;
  generate for (k = 0; k < NS; k = k + 1) begin : chk
    always @* begin
      if (we_q && a_q == k)      assert (tbl[k*W +: W] == wdata);          // open: follows the staging register
      else if (written[k])       assert (tbl[k*W +: W] == ref_words[k]);   // closed: holds what it was given
    end
  end endgenerate
  // environment: the staging register does not change on the edge that closes a gate
  reg [W-1:0] d_prev; reg we_qq = 0;
  always @(posedge clk) begin d_prev <= wdata; we_qq <= we_q; end
  always @* if (we_qq) assume (wdata == d_prev);
`ifdef COVER
  always @* cover (written == {NS{1'b1}} && !we_q);
`endif
endmodule
