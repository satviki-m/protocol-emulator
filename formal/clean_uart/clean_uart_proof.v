// A clean UART signal is always measured right: whatever the bytes, however long it lasts, at any bit time.
//
// The sender (all of it free within these rules, `t` clocks per bit, `d` clocks of timing error, d <= t / 58):
//   * wire A carries frames of 10 bits: start bit 0, eight data bits of any value, stop bit 1;
//   * a level that stands for n bits lasts n * t clocks, give or take d;
//   * the next frame follows at once, or after a pause: high for 12 bits or more, but under 17 ms;
//   * wire B is still.
// Listening starts anywhere, also in the middle of a frame. Proved, when the measurement decides:
//   * the bit time is right within d as soon as one single bit was among the first 12 pulses;
//   * no pulse was off the bit grid, no low longer than 9 bits, the line idles high, there is no clock;
//   * after 15 frames since the first pause: the frame length is 10, unless the bytes happen to read as 15 good frames in
//     a row of a shorter length too (then the shortest is taken).
// The proof is by induction, so it holds for a signal of any length.
`default_nettype none
module clean_uart_proof (input wire clk);
  localparam [19:0] SAT = 20'hFFFFF;
  localparam W = 17;                                           // enough for 1200 baud: 50000 clocks
  (* anyconst *) wire [W-1:0] t, d;
  (* anyseq *)   wire         a;
  wire b = 1'b0;
  always @* assume (t >= 58 && t <= 17'd52000 && {6'd0, d} * 58 <= {6'd0, t});

  reg past = 1'b0, run = 1'b0, over = 1'b0;                    // clear, listen, decided
  wire decide;
  always @(posedge clk) begin past <= 1'b1;  run <= !past || (run && !decide);  over <= over || (run && decide); end

  wire        clocked, clock_is_b, idle_a, idle_b, line_idle, data_changes_high, data_changes_low, data_falling,
              data_edges_ge4, nine_bits, on_grid, low_le9, can_shape, line_coded, confirmed, good_enough, failed, short_low,
              parity_steady, parity_odd;
  wire [19:0] clock_half, unit;
  wire [3:0]  frame_length;
  wire [2:0]  lead;
  detect_measure dut (.clk(clk), .clear(!past), .run(run), .watch_start(1'b0), .watch(1'b0), .judge(1'b0),
      .prog(3'd0), .watch_frame(3'd0), .data_bits(4'd8), .want_odd(1'b0), .load_unit(20'd0), .got(1'b0), .got_status(1'b0),
      .got_byte(8'd0), .a(a), .b(b), .decide(decide), .clocked(clocked), .clock_is_b(clock_is_b), .idle_a(idle_a),
      .idle_b(idle_b), .line_idle(line_idle), .data_changes_high(data_changes_high), .data_changes_low(data_changes_low),
      .data_falling(data_falling), .data_edges_ge4(data_edges_ge4), .nine_bits(nine_bits), .clock_half(clock_half),
      .unit(unit), .frame_length(frame_length), .on_grid(on_grid), .low_le9(low_le9), .can_shape(can_shape),
      .line_coded(line_coded), .lead(lead), .confirmed(confirmed), .good_enough(good_enough), .failed(failed),
      .short_low(short_low), .parity_steady(parity_steady), .parity_odd(parity_odd));

  // internal signals, connected in the .sby script: only for the invariants
  (* keep *) wire [19:0] p_sub, p_width0;
  (* keep *) wire [5:0]  p_units, p_in_frame, p_held;
  (* keep *) wire [22:0] p_total;
  (* keep *) wire [2:0]  p_ones, p_best_index;
  (* keep *) wire [1:0]  p_level;
  (* keep *) wire [7:0]  p_edges0, p_edges1, p_measured;
  (* keep *) wire [3:0]  p_off_grid, p_max_low, p_best, p_bits3, p_streak3;
  (* keep *) wire        p_strobe, p_has10, p_measure, p_single;
  (* keep *) wire [6:0]  p_rounded;
  (* keep *) wire        p_near, p_learning, p_too_short, p_cleared;
  (* keep *) wire [19:0] p_restart_below;

  function [20:0] times(input [3:0] k, input [W-1:0] x);       // k * x, as shifts and adds
    times = (k[0] ? {4'd0, x} : 21'd0) + (k[1] ? {3'd0, x, 1'd0} : 21'd0) + (k[2] ? {2'd0, x, 2'd0} : 21'd0) +
            (k[3] ? {1'd0, x, 3'd0} : 21'd0);
  endfunction

  // ---- the sender ----
  reg          a_q;
  reg  [19:0]  age;                                            // clocks since the latest edge
  reg  [3:0]   cells;                                          // whole bits in that, up to 12
  reg  [W-1:0] phase;                                          // and the rest
  reg  [3:0]   pos;                                            // bit of the frame (0..9) at which this level started
  reg          known_edge;                                     // the latest edge was seen (else: it was before listening)
  wire         chg     = past && a != a_q;
  wire         early   = phase + d >= t;                       // the next bit is about to start
  wire [3:0]   n       = cells + {3'd0, early};                // length of the level that ends at an edge now
  wire         in_time = early || (cells != 0 && phase <= d);
  wire         pause   = cells == 4'd12;
  wire [4:0]   next    = pos + n;
  always @(posedge clk) begin
    a_q <= a;
    if (chg) begin
      age <= 20'd1;  cells <= 0;  phase <= 1;  pos <= next >= 5'd10 ? 4'd0 : next[3:0];
    end else begin
      if (age != SAT) age <= age + 20'd1;
      if (cells != 4'd12) begin
        if (phase + 1 == t) begin phase <= 0;  cells <= cells + 4'd1; end else phase <= phase + 1;
      end
    end
    known_edge <= past && (known_edge || chg);
  end
  always @* begin
    if (chg) begin
      if (a_q) assume (pause || (in_time && next <= 5'd10));   // a high: in the frame, up to its end, or a pause
      else     assume (in_time && next <= 5'd9);               // a low: the start bit and zeros, never the stop bit
    end else if (!a_q) assume (pos + cells < 5'd9 || (pos + cells == 5'd9 && phase < d));      // it does end in time
    assume (age < 20'd1040000);                                // shorter than the silence that ends listening
  end
  // where it starts: anywhere in a frame, or in a pause
  always @* if (!past) assume (a_q == a && age != 0 && cells <= 12 && phase < t && pos <= 9 && (pos != 0 || !a) &&
                               (a || pos + cells <= 9) && (!a || pos != 0) &&
                               (pause ? age >= times(4'd12, t) : age == times(cells, t) + phase));

  // ---- the claims ----
  reg        single;                                           // a level of one bit has been measured
  reg        aligned;                                          // a frame has started after a pause, with the bit time known
  reg  [3:0] frames;                                           // complete frames since then, up to 15
  wire       complete = chg && p_edges0 != 0;
  reg  [3:0] strobes;                                          // bits sampled since the latest edge, up to 15
  wire       frame_ok = p_strobe && a_q && aligned && pos + strobes == 5'd9;            // the stop bit is sampled
  always @(posedge clk)
    if (!past) begin single <= 1'b0;  aligned <= 1'b0;  frames <= 0;  strobes <= 0; end
    else if (run && !decide) begin
      if (complete && n == 4'd1) single <= 1'b1;
      if (complete && single && a_q && pause) aligned <= 1'b1;
      strobes <= chg ? 4'd0 : strobes + (p_strobe && strobes != 4'd15);
      if (frame_ok && frames != 4'd15) frames <= frames + 4'd1;
    end
  // running sums, in place of products: `cells` bits of `t` clocks, and the design's `units` bits of `unit` clocks
  // The pulses in the average add up to `sum_low` to `sum_high`
  reg [20:0] bits_t, sum_low, sum_high;
  wire [W-1:0] t_low = t - d, t_high = t + d;
  wire [20:0] bits_u, units_t, slack, over_u, under_u;
  wire [3:0]  bits;
  wire        close;
  drift sums (.clk(clk), .restart(chg || !past), .more(p_sub + 20'd1 == unit && p_units < 6'd13), .unit(unit), .t(t), .d(d),
              .bits_u(bits_u), .units_t(units_t), .slack(slack), .over_u(over_u), .under_u(under_u), .n(bits), .close(close));
  always @(posedge clk) begin
    if (chg) bits_t <= 0; else if (cells != 4'd12 && phase + 1 == t) bits_t <= bits_t + t;
    if (!past) begin sum_low <= 0;  sum_high <= 0; end
    else if (p_measure && p_single) begin
      sum_low  <= p_ones == 3'd7 ? 21'd0 : sum_low + t_low;
      sum_high <= p_ones == 3'd7 ? 21'd0 : sum_high + t_high;
    end
  end
  always @* if (!past) assume (bits_t == times(cells, t));
  always @* if (p_edges0 > 8'd12) assume (single);             // the one thing asked of the bytes

  // running sums: `cells` and `units` whole bits, in clocks
  wire near = unit >= t_low && unit <= t_high;
  // Each group is one job (GOAL). Every job may assume that all groups held in the clock before (`held`; NEEDS picks the ones
  // it uses, which makes it faster), and has to show its own in this clock; together the jobs are one induction.
  wire [23:1] g;
  reg         held = 1'b1;
  always @(posedge clk) held <= !past || &(g | ~`NEEDS);
  always @* assume (held);
  // some groups follow from others in the same clock (never in a circle: 1, 5, 8, 9, 13, 15 to 18 before 10 before 11 before 14;
  // 20 after 8, 9 and 17, 21 after 13 and 23, 22 and 23 before 11)
  always @* if (past && `GOAL == 10) assume (g[1] && g[5] && g[8] && g[9] && g[18]);
  always @* if (past && `GOAL == 21) assume (g[13] && g[23]);
  always @* if (past && `GOAL == 20) assume (g[5] && g[8] && g[9] && g[17]);
  always @* if (past && `GOAL == 11) assume (g[1] && g[5] && g[8] && g[10] && g[21] && g[22] && g[23]);
  always @* if (past && `GOAL == 14) assume (g[1] && g[5] && g[8] && g[9] && g[10] && g[11] && g[13] && g[21] && g[15] && g[16] && g[22] && g[23]);
  always @* if (past) assert (g[`GOAL]);
  // what the design has ready a clock or two after an edge: in every job, as each needs only itself
  reg past2 = 1'b0;
  always @(posedge clk) past2 <= past;
  always @* if (past) begin
    assert (p_cleared);
    if (!over && p_width0 >= 20'd2) assert (p_learning == (p_edges0 <= 8'd12) && p_restart_below == unit - (unit >> 2));
    if (!over && p_width0 >= 20'd3) assert (p_too_short == (p_width0 < unit - (unit >> 2)));
  end
  // the claims
  assign g[1] = !single || near;
  assign g[2] = p_off_grid == 0 && line_idle && p_max_low <= 4'd9;
  assign g[3] = (!clocked || !past2) && p_edges1 == 0 && !lead[0] && !(lead[2] && short_low) &&      // no NEC leader, no 1-Wire presence
                (!lead[1] || t >= 2800) &&                     // a low of 440 us is 9 bits at most ...
                (!short_low || t <= 1000) &&                   // ... and no single bit is then under 15 us
                (!lead[2] || lead[1]);
  assign g[4] = !over || ((p_measured < 8 || on_grid) && (p_max_low == 0 || low_le9 || frame_length == 4'd0) &&
                          (frames != 4'd15 || (p_has10 && p_best == 4'd15 &&             // a shorter length can only tie
                                               frame_length >= 4'd7 && frame_length <= 4'd10)));
  // what makes the induction go through
  assign g[5] = run != over && (p_edges0 != 0) == known_edge && (!over || known_edge) && (!aligned || single) && (!single || p_edges0 >= 8'd2) &&
                (frames == 0 || aligned) && (single || unit >= {t, 1'b0} - d) && (p_measured == 0 || p_edges0 > 8'd12);
  assign g[6]  = p_total >= sum_low && p_total <= sum_high;
  assign g[19] = sum_low == times({1'b0, p_ones}, t_low) && sum_high == times({1'b0, p_ones}, t_high) &&
                 (p_ones != 3'd7 || (sum_low + t_low == {t_low, 3'd0} && sum_high + t_high == {t_high, 3'd0}));
  assign g[7] = p_streak3 >= frames && p_best >= p_streak3 && (p_best != p_streak3 || p_best == 0 || p_has10) &&
                (!p_has10 || p_best_index <= 3'd3) && !(p_held[3] && aligned);
  assign g[8] = over || (phase < t && cells <= 4'd12 && pos <= 4'd9 && (a_q ? pos != 0 : pos + cells <= 5'd9) &&
                         age >= bits_t && (pause || age == bits_t + phase));
  assign g[9] = over || (p_level == {1'b0, a_q} && (known_edge ? p_width0 == age : p_width0 <= age));
  // the counter of the design against the sender's: `units` bits of `unit` clocks, `cells` bits of `t`
  wire timed = !over && known_edge && single;
  assign g[10] = !timed || (p_sub < unit && age >= bits_u && (p_units >= 6'd13 || age == bits_u + p_sub) &&
                 (p_units > 6'd14 ? strobes == 4'd15 : strobes == p_units[3:0] + (p_sub >= unit[19:1])));
  assign g[11] = !timed || (pause && p_units >= 6'd11) ||
                 (p_units == cells        && units_t == bits_t)     ||
                 (p_units == cells + 7'd1 && units_t == bits_t + t) ||
                 (cells == p_units + 7'd1 && units_t + t == bits_t);
  assign g[22] = !timed || units_t == times(bits, t);
  assign g[23] = !timed || (close && bits == (p_units > 6'd13 ? 4'd13 : p_units[3:0]));
  assign g[13] = !timed || ((slack == times(bits, d)));
  assign g[21] = !timed || {slack, 2'd0} <= {6'd0, t};
  // no level is shorter than a bit, and a single bit is one bit long
  assign g[20] = over || !known_edge || !chg || (n == 4'd1 ? age >= t_low && age <= t_high : age >= {t, 1'b0} - d);
  // a pulse is counted as the bits it stands for, close enough to the grid
  assign g[14] = !timed || !chg || (pause ? p_rounded >= 7'd11 : p_rounded == n && p_near);
  assign g[15] = over || bits_t == times(cells, t);
  assign g[16] = !timed || bits_u == times(bits, unit[W-1:0]);
  assign g[17] = over || (cells == 0 ? bits_t == 0 : cells == 1 ? bits_t == t : bits_t >= {t, 1'b0} && bits_t <= times(4'd12, t));
  assign g[18] = !timed || (bits == 0 ? bits_u == 0 : bits == 1 ? bits_u == unit :
                            bits_u >= {unit, 1'b0} && bits_u <= times(4'd13, unit[W-1:0]));
  // the trial of 10 bits is in step with the frames once one has started after a pause
  assign g[12] = over || ((!p_in_frame[3] || (known_edge && p_bits3 >= strobes && p_bits3 <= 4'd9)) &&
                          (!aligned || (pos + strobes < 5'd10 ? p_in_frame[3] && p_bits3 == pos + strobes
                                                              : !p_in_frame[3] && a_q)));
endmodule
