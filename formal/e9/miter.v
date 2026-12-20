// E9: equivalence miter. The table is a free input (any contents) that is assumed
// stable after the first cycle. Reset is free (can happen at any time) except that
// the first cycle is a reset so both models start in a defined state.
`default_nettype none
module miter #(
    parameter ABITS = 3,
    parameter NS    = 1 << ABITS,
    parameter W     = 3 * (4 + ABITS) + 10
) (
    input wire            clk,
    input wire            rst_n,
    input wire            tick,
    input wire [13:0]     ext
);
  // The table is one arbitrary but constant value: the proof covers every table.
  (* anyconst *) wire [NS*W-1:0] tbl;
  wire [ABITS-1:0] s_r, s_o;
  wire [7:0] p_r, p_o;
  wire [3:0] c_r, c_o;
  wire [W-1:0]  word_o;
  wire [NS-1:0] oh_o;
  wire [4:0] dw_r, up_o;

  engine_ref #(.ABITS(ABITS)) r (.clk(clk), .rst_n(rst_n), .tick(tick), .ext(ext), .tbl(tbl),
                                 .state(s_r), .pins(p_r), .c0(c_r), .dwell_o(dw_r));
  engine_opt #(.ABITS(ABITS)) o (.clk(clk), .rst_n(rst_n), .tick(tick), .ext(ext), .tbl(tbl),
                                 .state(s_o), .pins(p_o), .c0(c_o), .word_o(word_o), .oh_o(oh_o), .up_o(up_o));

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  always @* begin
    if (first) assume (!rst_n);
  end

  always @* if (!first) begin
    // P9: optimized engine equals golden model
    assert (s_r == s_o);
    assert (p_r == p_o);
    assert (c_r == c_o);
    // inductive strengthening invariants of the optimized engine
    assert (word_o == tbl[s_o*W +: W]);
    assert ((dw_r + up_o) == word_o[3*(4+ABITS)+5 +: 5]);
    assert (oh_o != 0 && (oh_o & (oh_o - 1'b1)) == 0);
  end
endmodule
