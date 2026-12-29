// detect_measure: what the protocol detector measures on its two inputs. Counters, timers and flags only.
// Register for register this is the `Detector`, `Pin`, `Frame` and `TxGate` classes of sw/model/autodetect.py; the
// decision that follows listening (rates, signatures, loading) is in autodetect.v.
//
// Two phases. While `run` is high it listens and measures. After the decision, `watch` keeps a few of the same counters
// running to count good frames for the transmit gate (`confirmed`): the measured unit and half period stay frozen.
`default_nettype none
module detect_measure (
    input  wire        clk,
    input  wire        clear,           // forget everything and take the present levels as the idle levels
    input  wire        run,             // listen
    input  wire        watch_start,     // one clock: forget half-seen frames before watching
    input  wire        watch,           // detection is over: count good frames
    input  wire        judge,           // we are not sending ourselves, so what is on the wire may be judged
    input  wire [1:0]  kind,            // what is watched for: 1 UART, 2 I2C, 3 CAN, 0 nothing
    input  wire [2:0]  watch_frame,     // UART: frame length - 7
    input  wire        a,               // the two inputs, already synchronized and filtered
    input  wire        b,
    output wire        decide,          // enough has been seen: the features below are about to become final
    output wire        clocked,         // one input is a clock ...
    output wire        clock_is_b,      // ... this one
    output wire        idle_a,          // level in the latest gap of each input
    output wire        idle_b,
    output reg         line_idle,       // input A as the only signal: its level in the latest pause
    output wire        data_changes_high,
    output wire        data_changes_low,
    output wire        data_falling,    // the data changes more often while the clock is high: sample the falling edge
    output wire        data_edges_ge4,
    output wire        nine_bits,
    output wire [19:0] clock_half,      // shortest pulse of the clock input
    output wire [19:0] unit,            // bit time of input A in clocks (all ones: none yet)
    output wire [3:0]  frame_length,    // 0: none
    output wire        on_grid,
    output wire        low_le9,
    output reg         can_shape,
    output wire        line_coded,
    output reg  [2:0]  lead,            // {presence, 1-Wire reset, NEC leader}
    output reg         short_low,       // a low under 15 us was seen: 1-Wire has them, a UART slow enough to mimic it not
    output wire        confirmed        // 31 good frames in a row
);
  localparam [19:0] SAT = 20'hFFFFF;
  localparam [7:0]  DECIDE_EDGES = 8'd255;       // on one input: all that its counter holds
  localparam [7:0]  MIN_EDGES = 8'd8, LEARN_EDGES = 8'd12;
  localparam [6:0]  PAUSE_UNITS = 7'd11;
  localparam [3:0]  FRAMES_NEEDED = 4'd12;
  localparam [1:0]  K_UART = 2'd1, K_I2C = 2'd2, K_CAN = 2'd3;

  wire listen  = run && !decide;
  wire step    = listen || watch;                  // time passes
  wire judging = listen || (watch && judge);       // edges and frames count

  // ---- per input ----
  wire [1:0]  in = {b, a};
  reg  [1:0]  level, idle, gapped, not8, not9, pending;   // pending: the latest edge is not yet counted high or low
  reg  [19:0] width    [0:1];          // clocks the present level has lasted
  reg  [19:0] shortest [0:1];
  reg  [7:0]  edges    [0:1];
  reg  [1:0]  stretched[0:1];          // a low / high pulse has lasted longer than a half period
  reg  [7:0]  ch_high  [0:1];
  reg  [7:0]  ch_low   [0:1];
  reg  [7:0]  burst    [0:1];
  reg  [4:0]  burst18  [0:1];          // burst modulo 18
  wire [1:0]  chg = in ^ level;
  wire [1:0]  long_pulse;              // width >= 4 * shortest: a gap
  wire [1:0]  much_shorter;            // width < 3/4 of the shortest so far
  wire [1:0]  is_clock;

  genvar p;
  generate
    for (p = 0; p < 2; p = p + 1) begin : pin
      wire [19:0] w          = width[p];
      wire [19:0] w_next     = chg[p] ? 20'd1 : (w == SAT) ? SAT : w + 20'd1;
      wire        other_chg  = chg[1-p];
      // a data edge within a quarter half period before the other input's edge belongs to that edge
      wire [19:0] quarter    = (edges[1-p] >= 8'd3) ? {2'd0, shortest[1-p][19:2]} : 20'd0;
      wire        settle     = (pending[p] || chg[p]) && listen && (other_chg || w_next >= quarter);
      // the edge before this one was never counted: count it now, against the other level as it is at this edge
      wire        stale      = pending[p] && chg[p] && listen;
      wire        was_other  = (p == 1 && chg[0]) ? in[0] : level[1-p];
      wire        add_high   = (stale && was_other) || (settle && in[1-p]);
      wire        add_low    = (stale && !was_other) || (settle && !in[1-p]);
      wire        shorter    = w < shortest[p];
      // the shortest pulse including the one that just ended (frozen once detection is over)
      wire [19:0] new_short  = (shorter && !watch) ? w : shortest[p];
      // a pulse shorter than the shortest is neither, so `shortest` serves as well as `new_short` in both
      wire        gap        = long_pulse[p];
      wire        odd_len    = {1'b0, w} > {shortest[p], 1'b0} - {4'd0, shortest[p][19:3]};   // 1 7/8, for jitter
      wire        gap_seen   = chg[p] && judging && (watch || edges[p] != 0) && gap;    // a burst ended at this edge
      wire        end_cut    = run && decide && long_pulse[p];                         // or is cut off by silence
      wire        ended      = (gap_seen || end_cut) && (burst[p] != 0);
      wire [1:0]  this_level = level[p] ? 2'b10 : 2'b01;

      assign long_pulse[p]   = {2'd0, w} >= {shortest[p], 2'b00};
      assign much_shorter[p] = w < shortest[p] - (shortest[p] >> 2);
      assign is_clock[p]     = (edges[p] >= 8'd16) && stretched[p] != 2'b11;   // one level is always a half period

      always @(posedge clk) begin
        if (clear) begin
          level[p] <= in[p];  idle[p] <= in[p];  width[p] <= 0;  shortest[p] <= SAT;  gapped[p] <= 1'b0;
          edges[p] <= 0;  stretched[p] <= 0;  ch_high[p] <= 0;  ch_low[p] <= 0;  burst[p] <= 0;  burst18[p] <= 0;
          not8[p] <= 1'b0;  not9[p] <= 1'b0;  pending[p] <= 1'b0;
        end else if (watch_start) begin
          level[p] <= in[p];  width[p] <= 0;  burst[p] <= 0;  burst18[p] <= 0;
        end else begin
          if (ended) begin
            if (gapped[p]) begin                                 // the burst before the first gap may be a partial one
              not8[p] <= not8[p] || (burst[p][3:0] != 0);
              not9[p] <= not9[p] || (burst18[p] != 5'd2);
            end
            burst[p] <= 0;  burst18[p] <= 0;
          end
          if (step) begin
            width[p] <= w_next;
            if (chg[p]) level[p] <= in[p];
          end
          if (chg[p] && judging) begin
            if (ended) begin
              burst[p] <= 8'd1;  burst18[p] <= 5'd1;
            end else if (burst[p] != 8'hFF) begin
              burst[p] <= burst[p] + 8'd1;
              burst18[p] <= (burst18[p] == 5'd17) ? 5'd0 : burst18[p] + 5'd1;
            end
          end
          if (chg[p] && listen) begin
            if (edges[p] != 0) begin                             // the pulse that just ended is complete
              shortest[p] <= new_short;
              if (much_shorter[p])       stretched[p] <= (edges[p] < 8'd3) ? 2'b00 : this_level;
              else if (odd_len) begin
                stretched[p] <= stretched[p] | this_level;
                idle[p] <= level[p];                             // a clock stretches only where it rests
                if (gap) gapped[p] <= 1'b1;
              end
            end
            if (edges[p] != 8'hFF) edges[p] <= edges[p] + 8'd1;
          end
          if (listen) begin
            pending[p] <= (pending[p] || chg[p]) && !settle;
            if (add_high && ch_high[p] != 8'hFF) ch_high[p] <= ch_high[p] + 8'd1;
            if (add_low  && ch_low[p]  != 8'hFF) ch_low[p]  <= ch_low[p]  + 8'd1;
          end
        end
      end
    end
  endgenerate

  // ---- the decision condition ----
  wire [8:0] total  = {1'b0, edges[0]} + {1'b0, edges[1]};
  wire       silent = (width[0] == SAT) && (width[1] == SAT);
  assign decide = edges[0] == DECIDE_EDGES || edges[1] == DECIDE_EDGES || (silent && total >= {1'b0, MIN_EDGES});

  // ---- which input is a clock ----
  wire [1:0] candidate = {is_clock[1] && edges[0] >= 8'd2, is_clock[0] && edges[1] >= 8'd2};
  assign clocked    = |candidate;
  assign clock_is_b = candidate[1] && (!candidate[0] || edges[1] > edges[0]);
  wire d = !clock_is_b;                                   // index of the data input
  assign idle_a            = idle[0];
  assign idle_b            = idle[1];
  assign data_changes_high = ch_high[d] != 0;
  assign data_changes_low  = ch_low[d] != 0;
  assign data_falling      = ch_high[d] > ch_low[d];
  assign data_edges_ge4    = edges[d] >= 8'd4;
  assign nine_bits         = !not9[clock_is_b] && not8[clock_is_b];
  assign clock_half        = shortest[clock_is_b];

  // ---- the long low pulses of input A: an NEC leader, or a 1-Wire reset and presence, wherever they fall ----
  reg         release_ok;              // the latest high pulse lasted 10 to 70 us
  reg         wide_low;                // a low of 240 to 440 us was seen: not 1-Wire, whose lows never are (a UART's can be)
  wire        edge_a_now = step && chg[0];
  wire        pulse_a    = listen && chg[0] && (edges[0] != 0);  // a complete pulse of input A ends in this clock
  wire [19:0] wa         = width[0];

  always @(posedge clk) begin
    if (clear) begin
      lead <= 3'b000;  release_ok <= 1'b0;  wide_low <= 1'b0;  short_low <= 1'b0;
    end else if (pulse_a) begin
      if (!level[0] && wa < 20'd900) short_low <= 1'b1;
      if (level[0])
        release_ok <= wa >= 20'd600 && wa <= 20'd4200;
      else if (!lead[0] && wa > 20'd14400 && wa < 20'd26400) begin
        wide_low <= 1'b1;  lead <= 3'b000;
      end else if (!lead[0] && !lead[2]) begin                              // neither found yet
        if (lead[1] && wa >= 20'd3600 && wa <= 20'd14400 && release_ok)
          lead <= 3'b110;                                                   // reset, then 60 to 240 us low: presence
        else if (wa >= 20'd480000 && wa <= 20'd600000) lead <= 3'b001;      // 8 to 10 ms at 60 MHz
        else if (wa >= 20'd26400 && wa <= 20'd57600 && !wide_low) lead <= 3'b010;      // 440 to 960 us
        else                                           lead <= 3'b000;
      end
    end
  end

  // ---- the bit time of input A, and every pulse counted in bit times ----
  reg [19:0] unit_r, sub;
  reg [5:0]  units;
  reg [7:0]  measured;
  reg [3:0]  off_grid, max_low, max_high, burst_run;
  reg [5:0]  burst_units;
  reg [22:0] ones_total;
  reg [2:0]  ones;                                             // single-unit pulses collected for the average

  wire learn   = pulse_a && edges[0] <= LEARN_EDGES;
  wire restart = pulse_a && !learn && wa < unit_r - (unit_r >> 2);
  wire measure = pulse_a && !learn && !restart;

  wire [19:0] to_next   = unit_r - sub;                        // sub < unit_r: it restarts at every edge and unit
  wire        half_up   = {sub, 1'b0} >= {1'b0, unit_r};        // sub >= to_next, without waiting for the subtractor
  wire [6:0]  rounded   = {1'b0, units} + {6'd0, half_up};
  wire [19:0] remainder = half_up ? to_next : sub;
  wire        pause     = rounded >= PAUSE_UNITS;
  wire        single    = rounded == 7'd1 && remainder <= (unit_r >> 2);
  wire        refine    = measure && single && ones == 3'd7;
  wire [22:0] sum       = ones_total + {3'd0, wa} + 23'd4;
  wire [19:0] refined   = sum[22:3];
  wire [19:0] unit_meas = refine ? refined : unit_r;           // the unit after this pulse has been measured
  // compared with both units side by side: comparing with unit_meas would wait for `refine`, a second long chain
  wire        far       = refine ? remainder > (refined >> 2) : remainder > (unit_r >> 2);
  wire        off       = !pause && rounded <= 7'd15 && far;
  wire [3:0]  run_len   = (rounded > 7'd15) ? 4'd15 : rounded[3:0];
  wire [7:0]  bu_sum    = {2'd0, burst_units} + {1'b0, rounded};

  // the unit as it is after the edge (if any) of this clock
  wire [19:0] unit1 = (learn && wa < unit_r) ? wa : restart ? wa : unit_meas;
  wire [19:0] sub1  = edge_a_now ? 20'd0 : sub;
  wire [5:0]  units1 = edge_a_now ? 6'd0 : units;
  // Counting and the mid-bit strobe use the stored unit, not unit1: unit1 is at the end of the subtractors and adders
  // above, too long a path for one clock. The two differ only in the clock of an edge, where the counter is 0 or 1 and
  // a stored unit is at least 4 (formal/detect_timing proves the behaviour is the same).
  wire        counting = unit_r != SAT || (learn && wa < unit_r) || restart;
  // the unit changes only at an edge of A, where sub1 is 0: the count reaches it exactly, it never passes it
  // The adder works on the stored count, so that it does not wait for `step`; after an edge the count is 1, which is
  // never a whole or a half unit (a unit is at least 4).
  wire [19:0] sub_next  = sub + 20'd1;
  wire [19:0] sub_inc   = edge_a_now ? 20'd1 : sub_next;
  wire        unit_done = !edge_a_now && sub_next == unit_r;
  wire [19:0] sub2   = !counting ? sub1 : unit_done ? 20'd0 : sub_inc;
  wire [5:0]  units2 = (counting && unit_done && units1 != 6'd63) ? units1 + 6'd1 : units1;

  assign unit = unit_r;

  // ---- watching: what one edge of A says about a UART or CAN sender ----
  wire       stuffed  = burst_units >= 6'd30 && burst_run <= 4'd5;
  wire       edge_w   = watch && judge && chg[0];
  wire       w_off    = rounded == 7'd0 || (!pause && remainder > (unit_r >> 2));
  wire [5:0] at_end;                   // the frame trial of this length has reached its stop bit
  wire       uart_off = edge_w && kind == K_UART && w_off;            // a pulse off the bit grid: not this UART
  wire       uart_end = watch && kind == K_UART && at_end[watch_frame];
  wire       w_pause  = pause && level[0];                             // CAN: a pause after a frame
  wire       can_edge = edge_w && kind == K_CAN;
  wire       bits_add = measure && !pause || can_edge && !w_pause;
  wire       bits_end = measure && pause || can_edge && w_pause;

  always @(posedge clk) begin
    if (clear) unit_r <= SAT;
    else if (listen) unit_r <= unit1;

    if (clear || restart || watch_start) begin
      burst_units <= 0;  burst_run <= 0;
    end else if (bits_end) begin
      burst_units <= 0;  burst_run <= 0;
    end else if (bits_add) begin
      burst_units <= (bu_sum > 8'd63) ? 6'd63 : bu_sum[5:0];
      if (run_len > burst_run) burst_run <= run_len;
    end

    if (clear || restart || watch_start) begin
      sub <= 0;  units <= 0;
    end
    if (!clear && !watch_start && step) begin                  // a restart counts from this clock on, like any edge
      sub <= sub2;  units <= units2;
    end

    if (clear || restart) begin
      measured <= 0;  off_grid <= 0;  max_low <= 0;  max_high <= 0;  ones_total <= 0;  ones <= 0;
    end else if (measure) begin
      if (measured != 8'hFF) measured <= measured + 8'd1;
      if (single) begin
        if (ones == 3'd7) begin ones_total <= 0;  ones <= 0; end
        else begin ones_total <= ones_total + {3'd0, wa};  ones <= ones + 3'd1; end
      end
      if (off && off_grid != 4'hF) off_grid <= off_grid + 4'd1;
      if (!pause) begin
        if (level[0]) begin if (run_len > max_high) max_high <= run_len; end
        else          begin if (run_len > max_low)  max_low  <= run_len; end
      end
    end
  end

  // a burst long enough, in which no level lasted over 5 units, is what bit stuffing leaves behind
  // The decision falls in the first clock that allows it: on an input's 255th edge (nothing has been quiet) or on silence, when
  // both inputs have been quiet for the full 20 bits. So "quiet for 11 units" is silence and 11 units fitting in that.
  wire        long_quiet = silent && unit_r <= 20'd95325;
  always @(posedge clk)
    if (clear || restart) can_shape <= 1'b0;
    else if ((measure && pause && stuffed) || (run && decide && stuffed && long_quiet)) can_shape <= 1'b1;

  assign on_grid    = measured >= MIN_EDGES && {5'd0, off_grid} <= {1'b0, measured >> 5};
  assign low_le9    = max_low != 0 && max_low <= 4'd9;
  // only the level that is not idle counts: a gap between two words says nothing about the code
  assign line_coded = measured >= 8'd32 && (line_idle ? max_low : max_high) <= 4'd2;

  // ---- frame trials: for each length, how many frames in a row end with the line idle? ----
  // No timers: the bit-time counter restarts on every edge and gives one mid-bit strobe per bit time, shared by all
  // six trials, so each resynchronizes the way a UART receiver does.
  // No `counting` here: it waits for `restart`, and while the unit is unknown the counter stays at 0 anyway.
  wire strobe   = step && !edge_a_now && sub_next == {1'b0, unit_r[19:1]};  // not sub2: that waits for unit_done too
  wire flip     = measure && pause && level[0] != line_idle;   // the trials so far assumed the other polarity
  wire idle_now = flip ? level[0] : line_idle;
  wire forget   = clear || restart || flip || watch_start;

  always @(posedge clk)
    if (clear) line_idle <= 1'b1;
    else if (flip) line_idle <= level[0];

  reg  [3:0] best;                     // the longest run of good frames of any length ...
  reg  [2:0] best_index;               // ... and the shortest length that had it
  wire [5:0] beats, ties, reaches;
  reg         has10, has11;             // lengths 10 and 11 have had that run too
  wire       stop_good = level[0] == line_idle;                // the middle of the stop bit (no edge in this clock)

  genvar f;
  generate
    for (f = 0; f < 6; f = f + 1) begin : frame
      localparam [3:0] LAST = f + 6;                       // strobes before the stop bit of a frame of f+7 bit times
      localparam [2:0] INDEX = f;
      reg       running;
      reg [3:0] bits, streak;
      wire      start = chg[0] && judging && (!running || restart || flip) && in[0] != idle_now;
      wire [3:0] more = (streak == 4'hF) ? 4'hF : streak + 4'd1;
      wire      good = at_end[f] && stop_good;

      assign at_end[f] = running && judging && strobe && bits == LAST;
      assign beats[f]  = good && streak == best && best != 4'hF;
      assign reaches[f] = good && more == best;
      assign ties[f]   = reaches[f] && INDEX < best_index;

      always @(posedge clk) begin
        if (clear || watch_start) begin
          running <= 1'b0;  bits <= 0;  streak <= 0;
        end else begin
          if (restart || flip) begin
            running <= 1'b0;  bits <= 0;  streak <= 0;
          end
          if (at_end[f]) begin
            running <= 1'b0;  bits <= 0;  streak <= stop_good ? more : 4'd0;
          end else if (running && judging && strobe && !restart && !flip)
            bits <= bits + 4'd1;
          if (start) begin
            running <= 1'b1;  bits <= 0;
          end
        end
      end
    end
  endgenerate

  function [2:0] first(input [5:0] set);
    first = set[0] ? 3'd0 : set[1] ? 3'd1 : set[2] ? 3'd2 : set[3] ? 3'd3 : set[4] ? 3'd4 : 3'd5;
  endfunction

  always @(posedge clk) begin
    if (forget) begin
      if (!watch_start) begin best <= 0;  best_index <= 0;  has10 <= 1'b0;  has11 <= 1'b0; end   // the report keeps them
    end else if (listen) begin
      if (beats != 0) begin
        best <= best + 4'd1;  best_index <= first(beats);  has10 <= beats[3];  has11 <= beats[4];
      end else begin
        if (ties != 0)  best_index <= first(ties);
        if (reaches[3]) has10 <= 1'b1;
        if (reaches[4]) has11 <= 1'b1;
      end
    end
  end
  // On a tie the shortest length, with one exception: 8E1 frames (11) also pass as shorter ones, which would be received
  // wrongly. So a tie with 11 is 11, which nothing receives, unless 10, what nearly every sender uses, is in it too.
  wire [3:0] length = (has11 && !has10) ? 4'd11 : {1'b0, best_index} + 4'd7;
  assign frame_length = (best >= FRAMES_NEEDED) ? length : 4'd0;

  // ---- good frames in a row, for the transmit gate ----
  reg [4:0] count;
  reg       bad;                       // the burst under way has something wrong with it, or is not whole
  wire      ci        = clock_is_b;    // the clock input
  wire      i2c_edge  = watch && judge && kind == K_I2C && chg[ci];
  wire      whole     = !bad && burst18[ci] == 5'd2;
  wire [4:0] one_more = (count == 5'd31) ? 5'd31 : count + 5'd1;

  always @(posedge clk) begin
    if (clear || watch_start) begin
      count <= 0;  bad <= 1'b1;
    end else if (silent) begin             // 17 ms with nothing: the sender may be gone, confirm it again
      count <= 0;  bad <= 1'b1;
    end else if (uart_off) begin
      count <= 0;
    end else if (uart_end) begin
      count <= stop_good ? one_more : 5'd0;
    end else if (i2c_edge) begin
      if (long_pulse[ci]) begin count <= whole ? one_more : 5'd0;  bad <= 1'b0; end
      else if (much_shorter[ci]) begin count <= 0;  bad <= 1'b1; end
    end else if (can_edge) begin
      if (w_pause) begin count <= (!bad && stuffed) ? one_more : 5'd0;  bad <= 1'b0; end
      else if (w_off) begin count <= 0;  bad <= 1'b1; end
    end
  end

  assign confirmed = kind != 2'd0 && count == 5'd31;

`ifdef DETECT_PROOF
  `include "detect_timing_proof.vh"
`endif
endmodule
