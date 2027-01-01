// A clean UART signal, once its receiver is loaded, becomes known and stays known: no good frame is ever held against it.
//
// The sender is that of clean_uart_proof.v: `t` clocks per bit, `d` clocks of timing error (d <= t / 58). The loaded bit
// time is within `e` of `t` (e <= t / 52, 1.9 %; sw/tests/test_autodetect.py checks it for every standard rate). Watching
// starts in a pause, after 9 bits of it at least (clean_load_proof.v). The receiver delivers each byte rightly, after its last data bit and before
// the next frame: formal/uart_rx proves when it samples, the same Python test that these moments suit such a signal.
// Proved: the design never finds a frame wrong, and counts every one, so from the start of the 16th frame on the protocol
// is known, for good. (Only the first edge may count as one strike of the 15 that make it listen again: the pause before
// it was not measured from its beginning.)
// By induction, as in clean_uart_proof.v: one job for each group g.
`default_nettype none
module clean_watch_proof (input wire clk);
  localparam [19:0] SAT = 20'hFFFFF;
  localparam W = 17;
  (* anyconst *) wire [W-1:0] t, d, e, u;                      // u: the loaded bit time
  (* anyseq *)   wire         a, got;
  (* anyseq *)   wire [7:0]   got_byte;
  always @* assume (t >= 58 && t <= 17'd52000 && {6'd0, d} * 58 <= {6'd0, t} && {6'd0, e} * 52 <= {6'd0, t} &&
                    u + e >= t && u <= t + e);
  function [20:0] times(input [3:0] k, input [W-1:0] x);       // k * x, as shifts and adds
    times = (k[0] ? {4'd0, x} : 21'd0) + (k[1] ? {3'd0, x, 1'd0} : 21'd0) + (k[2] ? {2'd0, x, 2'd0} : 21'd0) +
            (k[3] ? {1'd0, x, 3'd0} : 21'd0);
  endfunction

  reg  past = 1'b0;                                            // watching
  always @(posedge clk) past <= 1'b1;
  wire line_idle, good_enough, confirmed, failed;
  wire [19:0] unit;
  detect_measure dut (.clk(clk), .clear(1'b0), .run(1'b0), .watch_start(!past), .watch(past), .judge(1'b1), .prog(3'd4),
      .watch_frame(3'd3), .data_bits(4'd8), .want_odd(1'b0), .load_unit({3'd0, u}), .got(got), .got_status(1'b0),
      .got_byte(got_byte), .a(a), .b(1'b0), .line_idle(line_idle), .unit(unit), .good_enough(good_enough),
      .confirmed(confirmed), .failed(failed));
  always @* if (!past) assume (line_idle);                     // measured before (clean_uart_proof.v)

  // internal signals, connected in the .sby script: only for the invariants
  (* keep *) wire [19:0] p_sub;
  (* keep *) wire        p_near;
  (* keep *) wire [5:0]  p_units, p_in_frame, p_held;
  (* keep *) wire [6:0]  p_rounded;
  (* keep *) wire [1:0]  p_level;
  (* keep *) wire [4:0]  p_count;
  (* keep *) wire [3:0]  p_bits, p_strikes;
  (* keep *) wire [7:0]  p_byte, p_got;
  (* keep *) wire        p_strobe, p_stopped, p_same, p_got_now, p_fail, p_pass;

  // ---- the sender, as in clean_uart_proof.v ----
  reg          a_q;
  reg  [19:0]  age;                                            // clocks since the latest edge, or since watching started
  reg  [3:0]   cells;                                          // whole bits in that, up to 12
  reg  [W-1:0] phase;                                          // and the rest
  reg  [3:0]   pos;                                            // bit of the frame (0..9) at which this level started
  reg          known_edge;                                     // an edge was seen; before that the line rests
  wire         chg     = past && a != a_q;
  wire         early   = phase + d >= t;
  wire [3:0]   n       = cells + {3'd0, early};
  wire         in_time = early || (cells != 0 && phase <= d);
  wire         pause   = cells == 4'd12;
  wire [4:0]   next    = pos + n;
  always @(posedge clk) begin
    a_q <= a;
    if (chg) begin
      age <= 20'd1;  cells <= 0;  phase <= 1;  pos <= next >= 5'd10 ? 4'd0 : next[3:0];
    end else if (past) begin
      if (age != SAT) age <= age + 20'd1;
      if (cells != 4'd12) begin
        if (phase + 1 == t) begin phase <= 0;  cells <= cells + 4'd1; end else phase <= phase + 1;
      end
    end
    known_edge <= past && (known_edge || chg);
  end
  always @* begin
    if (!past) assume (a && a_q && cells >= 9 && cells <= 12 && phase < t && pos == 9);
    if (chg) begin
      if (a_q) assume (pause || (in_time && next <= 5'd10));
      else     assume (in_time && next <= 5'd9);
    end else if (!a_q) assume (pos + cells < 5'd9 || (pos + cells == 5'd9 && phase < d));
  end

  // ---- the receiver: one byte per frame, the one on the wire, in time ----
  reg  [3:0] strobes;                                          // bits sampled since the latest edge, up to 15
  reg        due;                                              // a frame is under way or over, and its byte has not come
  wire       starts = chg && a_q && next >= 5'd10;             // a frame begins
  wire [4:0] at     = pos + strobes;                           // the bit sampled next
  always @(posedge clk) begin
    strobes <= !past || chg ? 4'd0 : strobes + (p_strobe && strobes != 4'd15);
    due     <= past && (starts || (due && !got));
  end
  always @* begin
    if (got) assume (due && known_edge && at >= 5'd9 && a_q && !chg && got_byte == p_byte);
    if (starts && known_edge) assume (!due && !p_got_now);
  end

  // ---- the claims ----
  reg  [5:0] begun;                                            // frames begun, up to 63
  always @(posedge clk) begun <= !past ? 6'd0 : begun + (starts && begun != 6'd63);
  reg  [20:0] bits_t;                                          // running sums, as in clean_uart_proof.v
  wire [20:0] bits_u, units_t, slack, over_u, under_u;
  wire [3:0]  bits;
  wire        close;
  drift sums (.clk(clk), .restart(chg || !past), .more(p_sub + 20'd1 == u && p_units < 6'd13), .unit({3'd0, u}), .t(t), .d(e),
              .bits_u(bits_u), .units_t(units_t), .slack(slack), .over_u(over_u), .under_u(under_u), .n(bits), .close(close));
  always @(posedge clk)
    if (chg || !past) bits_t <= 0; else if (cells != 4'd12 && phase + 1 == t) bits_t <= bits_t + t;
  wire timed = known_edge;
  wire [18:1] g;
  reg         held = 1'b1;
  always @(posedge clk) held <= !past || &(g | ~`NEEDS);
  always @* assume (held);
  // some groups follow from others in the same clock (never in a circle: 3 to 9 before 10, 10, 17 and 18 before 11 before 12 before 1)
  always @* if (past && `GOAL == 7)  assume (g[8]);
  always @* if (past && `GOAL == 10) assume (g[3] && g[4] && g[5] && g[9]);
  always @* if (past && `GOAL == 11) assume (g[3] && g[4] && g[5] && g[10] && g[7] && g[17] && g[18]);
  always @* if (past && `GOAL == 12) assume (g[3] && g[4] && g[5] && g[6] && g[7] && g[8] && g[9] && g[10] && g[11] && g[17] && g[18]);
  always @* if (past && `GOAL == 1)  assume (g[12] && g[13] && g[14] && g[5]);
  always @* if (past) assert (g[`GOAL]);
  // the claims
  assign g[1] = !(p_fail && known_edge) && !failed;
  assign g[2] = p_count >= (begun <= 6'd1 ? 6'd0 : begun <= 6'd16 ? begun - 6'd1 : 6'd15);
  assign g[15] = begun < 6'd16 || (good_enough && p_count >= 5'd15);
  // what makes the induction go through
  assign g[3] = unit == u && line_idle && p_level[0] == a_q && begun != 0 == known_edge;
  assign g[4] = phase < t && cells <= 4'd12 && pos <= 4'd9 && (a_q ? pos != 0 : pos + cells <= 5'd9) &&
                (!known_edge || (age >= bits_t && (pause || age == bits_t + phase)));
  assign g[5] = known_edge || (a_q && cells >= 9 && !p_in_frame[3] && !p_stopped && !due);
  assign g[6] = !known_edge || (cells == 0 ? bits_t == 0 : cells == 1 ? bits_t == t : bits_t >= {t, 1'b0});
  assign g[7] = !timed || {slack, 2'd0} <= {6'd0, t};
  assign g[8] = !timed || slack == times(bits, e);
  assign g[9] = !timed || bits_u == times(bits, u);
  assign g[10] = !timed || (p_sub < unit && age >= bits_u && (p_units >= 6'd13 || age == bits_u + p_sub) &&
                 (p_units > 6'd14 ? strobes == 4'd15 : strobes == p_units[3:0] + (p_sub >= unit[19:1])));
  assign g[11] = !timed || (pause && p_units >= 6'd11) ||
                 (p_units == cells        && units_t == bits_t)     ||
                 (p_units == cells + 7'd1 && units_t == bits_t + t) ||
                 (cells == p_units + 7'd1 && units_t + t == bits_t);
  assign g[17] = !timed || units_t == times(bits, t);
  assign g[18] = !timed || (close && bits == (p_units > 6'd13 ? 4'd13 : p_units[3:0]));
  assign g[12] = !timed || !chg || (pause ? p_rounded >= 7'd11 : p_rounded == n && n != 0 && p_near);
  assign g[13] = !p_held[3] && (!known_edge || (at < 5'd10 ? p_in_frame[3] && p_bits == at && !p_stopped
                                            : !p_in_frame[3] && a_q && p_stopped));
  // the byte: not yet delivered, being handed over, or found the same
  assign g[14] = !known_edge || (due ? !p_same && !p_got_now : p_got_now ? p_got == p_byte && at >= 5'd9 && !p_same : p_same);
  assign g[16] = p_strikes <= {3'd0, known_edge};
endmodule
