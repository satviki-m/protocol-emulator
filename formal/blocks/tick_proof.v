// The tick generator: with a fixed setting the ticks are exactly `period` clocks apart (0 counts as 1), and with `half`
// they are `period` and `period` + 1 apart in turn, so that eight ticks take 8 * period + 4 clocks.
`default_nettype none
module tick_proof (input wire clk);
  (* anyconst *) wire [15:0] period;
  (* anyconst *) wire        half;
  (* anyseq *)   wire        rst_n, run;
  wire tick;
  tick_gen dut (.clk(clk), .rst_n(rst_n), .run(run), .period(period), .half(half), .tick(tick));
  (* keep *) wire [15:0] p_count;
  (* keep *) wire        p_longer;

  reg         past = 1'b0;
  reg  [16:0] gap = 0;                 // clocks since the tick before, this one included; or since it was started
  reg         odd = 0;                 // an odd number of ticks so far
  wire        on   = rst_n && run;
  wire [16:0] each = {1'b0, period} + (period == 0);
  wire [16:0] want = each + (half && odd);
  always @(posedge clk) begin
    past <= 1'b1;
    gap  <= (!on || tick) ? 17'd0 : gap + 17'd1;
    odd  <= on && (odd ^ tick);
  end
  always @* if (!past) assume (!rst_n);
  always @* if (past && on) begin
    if (period != 0) assert (tick == (gap + 17'd1 == want));
    else             assert (tick == (gap == {16'd0, 1'b0}));      // every clock, whatever `half` says
  end
  always @* if (past) assert (p_count == gap[15:0] && !gap[16] && (!on || p_longer == (half && odd)) && gap < want + (gap == 0));
  always @* cover (past && on && tick && odd && half && period == 16'd7);
endmodule
