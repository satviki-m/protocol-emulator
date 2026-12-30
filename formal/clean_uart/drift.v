// Running sums that say how far a counter with the bit time `unit` can be from one with the bit time `t`, after a number
// of bits `n`: bits_u = n * unit, units_t = n * t, slack = n * d. While `unit` is within `d` of `t`, bits_u and units_t
// are within `slack` of each other. `over_u` and `under_u` are what is left over on either side, which turns that into two
// sums that stay exact:
//   bits_u + slack = units_t + over_u     units_t + slack = bits_u + under_u     both over at most 2 * slack
// It counts 13 bits at most, so with d <= 1000 nothing wraps. Proved here (PART) for any input; the proofs that use it
// (clean_uart_proof.v, clean_watch_proof.v) may assume the result.
`default_nettype none
module drift #(parameter W = 17) (
    input  wire         clk, restart, more,                    // back to 0 bits; one bit more
    input  wire [19:0]  unit,
    input  wire [W-1:0] t, d,
    output reg  [20:0]  bits_u, units_t, slack, over_u, under_u,
    output reg  [3:0]   n,                                     // bits counted
    output reg          close                                  // every bit so far was counted with a unit within d of t
);
  reg         past = 1'b0;
  wire        go = more && n != 4'd13;
  wire        near = {1'b0, unit} + d >= t && unit <= {1'b0, t} + d;
  wire [20:0] over_by = unit + d - t, under_by = t + d - unit;
  wire [20:0] bits_u_1 = bits_u + unit, units_t_1 = units_t + t, slack_1 = slack + d;     // with one bit more
  wire [20:0] over_1 = over_u + over_by, under_1 = under_u + under_by;
  wire [20:0] bits_u_n  = restart ? 21'd0 : go ? bits_u_1  : bits_u;                       // in the next clock
  wire [20:0] units_t_n = restart ? 21'd0 : go ? units_t_1 : units_t;
  wire [20:0] slack_n   = restart ? 21'd0 : go ? slack_1   : slack;
  wire [20:0] over_n    = restart ? 21'd0 : go ? over_1    : over_u;
  wire [20:0] under_n   = restart ? 21'd0 : go ? under_1   : under_u;
  wire        close_n   = restart || (close && (near || !go));
  always @(posedge clk) begin
    past   <= 1'b1;
    bits_u <= bits_u_n;  units_t <= units_t_n;  slack <= slack_n;  over_u <= over_n;  under_u <= under_n;
    close  <= close_n;
    n      <= restart ? 4'd0 : n + {3'd0, go};
  end
  wire exact = bits_u + slack == units_t + over_u && units_t + slack == bits_u + under_u;
  wire bounded = !close || (over_u <= {slack, 1'b0} && under_u <= {slack, 1'b0});
`ifdef PART
  always @* assume (d <= 17'd1000 && (past || restart));
  wire exact_1 = bits_u_1 + slack_1 == units_t_1 + over_1 && units_t_1 + slack_1 == bits_u_1 + under_1;
  // the four sums, each as it will be in the next clock and as it follows from this one
  wire [20:0] s1 = bits_u_n + slack_n, s2 = units_t_n + over_n, s3 = units_t_n + slack_n, s4 = bits_u_n + under_n;
  wire [20:0] c1 = restart ? 21'd0 : go ? bits_u_1 + slack_1  : bits_u + slack;
  wire [20:0] c2 = restart ? 21'd0 : go ? units_t_1 + over_1  : units_t + over_u;
  wire [20:0] c3 = restart ? 21'd0 : go ? units_t_1 + slack_1 : units_t + slack;
  wire [20:0] c4 = restart ? 21'd0 : go ? bits_u_1 + under_1  : bits_u + under_u;
  wire exact_n = s1 == s2 && s3 == s4;
  wire same    = s1 == c1 && s2 == c2 && s3 == c3 && s4 == c4;
  wire small_1 = !(close && near) || (over_1 <= {slack_1, 1'b0} && under_1 <= {slack_1, 1'b0});
  wire small_n = !close_n || (over_n <= {slack_n, 1'b0} && under_n <= {slack_n, 1'b0});
  wire range   = n <= 4'd13 && slack <= 21'd1000 * n;
  wire step    = !near || (over_by <= {d, 1'b0} && under_by <= {d, 1'b0});
  reg  exact_q, small_q;
  always @(posedge clk) begin exact_q <= exact_n;  small_q <= small_n; end
  // one induction, in jobs that build on each other within the clock: 1, 9 and 10 before 2 before 3; 4 and 5 before 6 before 7 before 8
  always @* begin
    if (`PART == 1 && past && exact) assert (exact_1);         // one more bit keeps the sums exact
    if (`PART == 2) begin assume (same && (restart || (exact && exact_1)));  assert (exact_n); end
    if (`PART == 3 && past) begin assume (exact_q);  assert (exact); end
    if (`PART == 9) assert (s1 == c1 && s2 == c2);
    if (`PART == 10) assert (s3 == c3 && s4 == c4);
    if (`PART == 4 && past) assert (range);
    if (`PART == 5 && past) assert (step);                     // a near unit adds at most 2 * d to what is left over
    if (`PART == 6 && past && bounded && range && step) assert (n == 4'd13 || small_1);
    if (`PART == 7) begin assume (restart || (bounded && (small_1 || !go)));  assert (small_n); end
    if (`PART == 8 && past) begin assume (small_q);  assert (bounded); end
  end
`else
  always @* if (past) assume (exact && bounded);
`endif
endmodule
