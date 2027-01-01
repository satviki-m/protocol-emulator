// detect_measure: what the protocol detector measures on its two inputs. Counters, timers and flags only.
// Register for register this is the `Detector`, `Pin`, `Frame` and `TxGate` classes of sw/model/autodetect.py; the
// decision that follows listening (rates, signatures, loading) is in autodetect.v.
//
// Two phases. While `run` is high it listens and measures. After the decision, once a receiver has been loaded and runs,
// `watch` keeps a few of the same counters running to judge every frame by the rules of the protocol (the `Checker` class):
// enough good ones in a row make it `known`, more let the transmit gate open (`confirmed`), too many bad ones are `failed`.
`default_nettype none
module detect_measure (
    input  wire        clk,
    input  wire        clear,           // forget everything and take the present levels as the idle levels
    input  wire        run,             // listen
    input  wire        watch_start,     // one clock: forget half-seen frames before watching
    input  wire        watch,           // detection is over: judge the frames
    input  wire        judge,           // we are not sending ourselves, so what is on the wire may be judged
    input  wire [2:0]  prog,            // the receiver that was loaded
    input  wire [2:0]  watch_frame,     // UART: frame length - 7
    input  wire [3:0]  data_bits,       // UART: data bits per frame
    input  wire        want_odd,        // UART: the parity that was loaded
    input  wire [19:0] load_unit,       // UART, CAN: the bit time that was loaded, taken over at `watch_start`
    input  wire        got,             // the receiver delivers got_byte in this clock ...
    input  wire        got_status,      // ... which is CAN's {stuff error, CRC ok} at the end of a frame
    input  wire [7:0]  got_byte,
    input  wire        a,               // the two inputs, already synchronized and filtered
    input  wire        b,
    output wire        decide,          // enough has been seen: the features below are about to become final
    output reg         clocked,         // one input is a clock ...
    output reg         clock_is_b,      // ... this one
    output wire        idle_a,          // level in the latest gap of each input
    output wire        idle_b,
    output reg         line_idle,       // input A as the only signal: its level in the latest pause
    output wire        data_changes_high,
    output wire        data_changes_low,
    output wire        data_falling,    // the data changes more often while the clock is high: sample the falling edge
    output wire        data_edges_ge4,
    output wire        nine_bits,
    output wire        eleven_bits,     // PS/2: every burst is 11 clocks
    output wire [19:0] clock_half,      // shortest pulse of the clock input
    output wire [19:0] unit,            // bit time of input A in clocks (all ones: none yet)
    output wire [3:0]  frame_length,    // 0: none
    output wire        on_grid,
    output wire        low_le9,
    output reg         can_shape,
    output wire        line_coded,
    output wire        runs_1_2,        // Manchester: pulses of 1 and 2 units in its order, and no frames
    output wire        pulse_cells,     // WS2812: every high pulse and the low after it make a cell of 1.25 us
    output wire        two_wire,        // USB low-speed: opposite levels that change together, both low for two bits at times
    output reg         break_seen,      // LIN, DMX512: input A was held at the level that is not idle for longer than a frame
    output reg  [2:0]  lead,            // {presence, 1-Wire reset, NEC leader}
    output reg         short_low,       // a low under 15 us was seen: 1-Wire has them, a UART slow enough to mimic it not
    output wire        parity_steady,   // the last bit of 11-bit frames is a parity bit: 12 in a row were right
    output reg         parity_odd,
    output wire        good_enough,     // enough good frames in a row, and none bad since, to call the protocol known
    output wire        confirmed,       // 31 good frames in a row
    output wire        failed           // 15 bad ones without `good_enough` in between: this is not the protocol
);
  localparam [19:0] SAT = 20'hFFFFF;
  localparam [7:0]  DECIDE_EDGES = 8'd255;       // on one input: all that its counter holds
  localparam [7:0]  MIN_EDGES = 8'd8, LEARN_EDGES = 8'd12;
  localparam [6:0]  PAUSE_UNITS = 7'd11, BREAK_UNITS = 7'd12;
  localparam [3:0]  FRAMES_NEEDED = 4'd12;
  localparam [4:0]  KNOWN_FRAMES = 5'd15, KNOWN_BURSTS = 5'd4;    // UART frames; clocked bursts and CAN frames
  localparam [2:0]  P_CLOCKED = 3'd1, P_CLOCKED9 = 3'd2, P_CAN = 3'd3, P_UART_RX = 3'd4, P_UART_PARITY = 3'd6;

  wire listen  = run && !decide;
  wire step    = listen || watch;                  // time passes
  wire judging = listen || (watch && judge);       // edges and frames count
  wire is_uart = prog == P_UART_RX || prog == P_UART_PARITY;
  wire is_sync = prog == P_CLOCKED || prog == P_CLOCKED9;            // clocked

  // ---- per input ----
  wire [1:0]  in = {b, a};
  reg  [1:0]  level, idle, gapped, not8, not9, eleven, not11, pending;   // pending: the latest edge is not yet counted high or low
  reg  [1:0]  start_seen;              // since this input's latest edge the other one fell while this one was high
  reg  [19:0] width    [0:1];          // clocks the present level has lasted
  reg  [19:0] shortest [0:1];
  reg  [7:0]  edges    [0:1];
  reg  [1:0]  stretched[0:1];          // a low / high pulse has lasted longer than a half period
  reg  [7:0]  ch_high  [0:1];
  reg  [7:0]  ch_low   [0:1];
  reg  [5:0]  burst    [0:1];          // edges since the latest gap: 0 for none, and right modulo 16
  reg  [4:0]  burst18  [0:1];          // burst modulo 18
  reg  [1:0]  full;                    // width has reached its end, SAT
  reg  [1:0]  spent;                   // edges has reached DECIDE_EDGES, its end
  wire [1:0]  chg = in ^ level;
  wire [1:0]  long_pulse;              // width >= 4 * shortest: a gap
  wire [1:0]  much_shorter;            // width < 3/4 of the shortest so far
  wire [1:0]  is_clock;
  wire [1:0]  nines;                   // I2C: the burst so far is a START and one or more groups of 9 clocks
  wire [1:0]  add_high, add_low;       // an edge is counted as made while the other input was high / low
  wire [1:0]  fell;                    // ... it was a fall, and the other input has not changed since

  genvar p;
  generate
    for (p = 0; p < 2; p = p + 1) begin : pin
      wire [19:0] w          = width[p];
      wire [19:0] w_next     = chg[p] ? 20'd1 : full[p] ? SAT : w + 20'd1;
      wire        other_chg  = chg[1-p];
      // a data edge within a quarter half period before the other input's edge belongs to that edge
      wire [19:0] quarter    = (edges[1-p] >= 8'd3) ? {2'd0, shortest[1-p][19:2]} : 20'd0;
      wire        settle     = (pending[p] || chg[p]) && step && (other_chg || w_next >= quarter);
      // the edge before this one was never counted: count it now, against the other level as it is at this edge
      wire        stale      = pending[p] && chg[p] && step;
      wire        was_other  = (p == 1 && chg[0]) ? in[0] : level[1-p];
      assign add_high[p]     = (stale && was_other) || (settle && in[1-p]);
      assign add_low[p]      = (stale && !was_other) || (settle && !in[1-p]);
      assign fell[p]         = settle && !in[p] && !other_chg;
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
      // I2C: after whole bytes and one more rising clock edge, a START without a STOP: count afresh from this edge
      wire        again      = start_seen[p] && nines[p];
      assign nines[p]        = burst18[p] == 5'd2 && burst[p] != 5'd2;                 // a lone clock pulse is no message

      assign long_pulse[p]   = {2'd0, w} >= {shortest[p], 2'b00};
      assign much_shorter[p] = w < shortest[p] - (shortest[p] >> 2);
      assign is_clock[p]     = (edges[p] >= 8'd16) && stretched[p] != 2'b11;   // one level is always a half period

      always @(posedge clk) begin
        if (clear) begin
          level[p] <= in[p];  idle[p] <= in[p];  width[p] <= 0;  full[p] <= 1'b0;  spent[p] <= 1'b0;  shortest[p] <= SAT;  gapped[p] <= 1'b0;
          edges[p] <= 0;  stretched[p] <= 0;  ch_high[p] <= 0;  ch_low[p] <= 0;  burst[p] <= 0;  burst18[p] <= 0;
          not8[p] <= 1'b0;  not9[p] <= 1'b0;  eleven[p] <= 1'b0;  not11[p] <= 1'b0;  pending[p] <= 1'b0;  start_seen[p] <= 1'b0;
        end else if (watch_start) begin
          level[p] <= in[p];  width[p] <= 0;  full[p] <= 1'b0;  burst[p] <= 0;  burst18[p] <= 0;  pending[p] <= 1'b0;  start_seen[p] <= 1'b0;
        end else begin
          if (ended) begin
            if (gapped[p]) begin                                 // the burst before the first gap may be a partial one
              not8[p] <= not8[p] || (burst[p][3:0] != 0);
              not9[p] <= not9[p] || !nines[p];
              if (burst[p] == 6'd22) eleven[p] <= 1'b1; else not11[p] <= 1'b1;
            end
            burst[p] <= 0;  burst18[p] <= 0;
          end
          if (step) begin
            width[p] <= w_next;
            full[p]  <= !chg[p] && (full[p] || w == SAT - 20'd1);
            if (chg[p]) level[p] <= in[p];
          end
          if (chg[p] && judging) begin
            if (ended) begin
              burst[p] <= 6'd1;  burst18[p] <= 5'd1;
            end else begin
              burst[p] <= (burst[p] == 6'd63) ? 6'd48 : burst[p] + 6'd1;
              burst18[p] <= again ? 5'd1 : (burst18[p] == 5'd17) ? 5'd0 : burst18[p] + 5'd1;
            end
          end
          if (chg[p] && step)           start_seen[p] <= 1'b0;
          else if (fell[1-p] && in[p])  start_seen[p] <= 1'b1;
          if (step) pending[p] <= (pending[p] || chg[p]) && !settle;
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
            if (!spent[p]) edges[p] <= edges[p] + 8'd1;
            if (edges[p] == DECIDE_EDGES - 8'd1) spent[p] <= 1'b1;
          end
          if (listen) begin
            if (add_high[p] && ch_high[p] != 8'hFF) ch_high[p] <= ch_high[p] + 8'd1;
            if (add_low[p]  && ch_low[p]  != 8'hFF) ch_low[p]  <= ch_low[p]  + 8'd1;
          end
        end
      end
    end
  endgenerate

  // ---- the decision condition ----
  // Much of the detector waits for it, so what it needs is ready in registers. Silence is long: edges were last counted well
  // before it, so `has_edges` may be a clock late.
  wire [8:0] total  = {1'b0, edges[0]} + {1'b0, edges[1]};
  reg        has_edges;
  always @(posedge clk) has_edges <= !clear && total >= {1'b0, MIN_EDGES};
  wire       silent = full[0] && full[1];
  assign decide = spent != 0 || (silent && has_edges);

  // ---- which input is a clock ----
  wire [1:0] candidate = {is_clock[1] && edges[0] >= 8'd2, is_clock[0] && edges[1] >= 8'd2};
  // in registers: only used once the decision has fallen, when the counts have stopped
  always @(posedge clk) begin
    clocked    <= |candidate;
    clock_is_b <= candidate[1] && (!candidate[0] || edges[1] > edges[0]);
  end
  wire d = !clock_is_b;                                   // index of the data input
  assign idle_a            = idle[0];
  assign idle_b            = idle[1];
  assign data_changes_high = ch_high[d] != 0;
  assign data_changes_low  = ch_low[d] != 0;
  assign data_falling      = ch_high[d] > ch_low[d];
  assign data_edges_ge4    = edges[d] >= 8'd4;
  assign nine_bits         = !not9[clock_is_b] && not8[clock_is_b];
  assign eleven_bits       = eleven[clock_is_b] && !not11[clock_is_b];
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

  // ---- WS2812: a high of 0.17 to 1.1 us and the low after it last 1 to 1.5 us together, and both lengths of high occur ----
  // A low of 10 us or more is the pause after which the LEDs show their colours.
  reg  [6:0] high;                     // the latest high pulse, up to 127 clocks; 0: none yet
  reg  [4:0] cells;
  reg        bad_cell, short_high, long_high;
  wire [7:0] cell_length = {1'b0, high} + {1'b0, wa[6:0]};
  wire       good_cell   = wa < 20'd128 && cell_length >= 8'd60 && cell_length <= 8'd90 && high >= 7'd10 && high <= 7'd66;
  always @(posedge clk) begin
    if (clear) begin
      high <= 0;  cells <= 0;  bad_cell <= 1'b0;  short_high <= 1'b0;  long_high <= 1'b0;
    end else if (pulse_a) begin
      if (level[0]) high <= (wa < 20'd128) ? wa[6:0] : 7'd127;
      else if (high != 0 && wa < 20'd600) begin
        if (!good_cell) bad_cell <= 1'b1;
        else if (cells != 5'd31) cells <= cells + 5'd1;
        if (high <= 7'd30) short_high <= 1'b1;
        if (high >= 7'd34) long_high <= 1'b1;
      end
    end
  end
  assign pulse_cells = cells >= 5'd20 && !bad_cell && short_high && long_high;

  // ---- USB low-speed: how often the wires swapped their opposite levels, and the end of a packet, both low for 80 clocks ----
  // Looked at 5 clocks after an edge, so that it does not matter which wire changes first.
  reg  [2:0] stable;                   // clocks since the latest edge of either input, up to 7
  reg  [4:0] swaps;
  reg  [1:0] both_high;
  reg        last_state, end_seen;
  reg  [6:0] both_low;                 // clocks both have been low, up to 127
  always @(posedge clk) begin
    if (clear) begin
      stable <= 3'd7;  swaps <= 0;  both_high <= 0;  last_state <= a;  both_low <= 0;  end_seen <= 1'b0;
    end else if (listen) begin
      if (chg != 0)            stable <= 3'd1;
      else if (stable != 3'd7) stable <= stable + 3'd1;
      if (chg == 0 && stable == 3'd4) begin
        if (a != b) begin
          last_state <= a;
          if (a != last_state && swaps != 5'd31) swaps <= swaps + 5'd1;
        end else if (a && both_high != 2'd3) both_high <= both_high + 2'd1;
      end
      if (chg != 0) begin
        if (both_low >= 7'd60 && both_low <= 7'd100) end_seen <= 1'b1;
        both_low <= {6'd0, !a && !b};
      end else if (!a && !b && both_low != 7'd127) both_low <= both_low + 7'd1;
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

  reg         learning;                // the next pulse is one of the first; a clock late, edges are 4 clocks apart or more
  always @(posedge clk) learning <= edges[0] <= LEARN_EDGES;
  wire learn   = pulse_a && learning;
  // a pulse shorter than 3/4 of a unit: start over. The unit changes only at an edge, and the next edge is at least 4 clocks
  // later, so there is time to have the answer ready.
  reg  [19:0] restart_below;
  reg         too_short;
  always @(posedge clk) begin
    restart_below <= unit_r - (unit_r >> 2);
    too_short     <= !full[0] && wa + 20'd1 < restart_below;
  end
  wire restart = pulse_a && !learn && too_short;
  wire measure = pulse_a && !learn && !restart;

  // where `sub` stands in the present unit, worked out along with it so that an edge does not have to wait for it
  reg         half_up;                                         // half a unit or more: round up
  reg         near;                                            // within a quarter of a whole number of units
  wire [6:0]  rounded   = {1'b0, units} + {6'd0, half_up};
  wire        pause     = rounded >= PAUSE_UNITS;
  wire        single    = rounded == 7'd1 && near;
  wire        refine    = measure && single && ones == 3'd7;
  wire [22:0] sum       = ones_total + {3'd0, wa} + 23'd4;
  wire [19:0] refined   = sum[22:3];
  wire [19:0] unit_meas = refine ? refined : unit_r;           // the unit after this pulse has been measured
  wire        off       = !pause && rounded <= 7'd15 && !near;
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
  assign two_wire = swaps >= 5'd24 && both_high <= 2'd1 && end_seen && unit_r >= 20'd38 && unit_r <= 20'd42;

  wire       stuffed  = burst_units >= 6'd30 && burst_run <= 4'd5;

  always @(posedge clk) begin
    if (clear) unit_r <= SAT;
    else if (listen) unit_r <= unit1;
    else if (watch_start && !is_sync) unit_r <= load_unit;     // from here on frames are judged as the receiver is set

    if (clear || restart || (measure && pause)) begin
      burst_units <= 0;  burst_run <= 0;
    end else if (measure) begin
      burst_units <= (bu_sum > 8'd63) ? 6'd63 : bu_sum[5:0];
      if (run_len > burst_run) burst_run <= run_len;
    end

    if (clear || restart || watch_start) begin
      sub <= 0;  units <= 0;  half_up <= 1'b0;  near <= 1'b1;
    end
    if (!clear && !watch_start && step) begin                  // a restart counts from this clock on, like any edge
      sub <= sub2;  units <= units2;
      half_up <= !edge_a_now && !unit_done && {sub_next, 1'b0} >= {1'b0, unit_r};
      near    <= edge_a_now || unit_done || sub_next <= (unit_r >> 2) || sub_next >= unit_r - (unit_r >> 2);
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
  assign low_le9    = max_low != 0 && max_low <= (frame_length == 4'd11 ? 4'd10 : 4'd9);      // start, data and parity bits
  // only the level that is not idle counts: a gap between two words says nothing about the code
  assign line_coded = measured >= 8'd32 && (line_idle ? max_low : max_high) <= 4'd2;

  reg  [3:0] best;                     // the longest run of good frames of any length
  wire [5:0] at_end;                   // the frame trial of this length has reached its stop bit
  wire [5:0] in_frame, at_start, all_read;   // it is in a frame; at its start bit; past its data bits, or in no frame

  // ---- frame trials: for each length, how many frames in a row end with the line idle? ----
  // No timers: the bit-time counter restarts on every edge and gives one mid-bit strobe per bit time, shared by all
  // six trials, so each resynchronizes the way a UART receiver does.
  // No `counting` here: it waits for `restart`, and while the unit is unknown the counter stays at 0 anyway.
  wire strobe   = step && !edge_a_now && sub_next == {1'b0, unit_r[19:1]};  // not sub2: that waits for unit_done too
  reg  idle_sure;                                              // a pause at the idle level was seen: the other one is a break
  // the trials so far assumed the other polarity
  wire flip     = measure && pause && level[0] != line_idle && !idle_sure && best < FRAMES_NEEDED;
  reg  idle_3_5;                       // the line was idle for 3 to 5 units
  always @(posedge clk) begin
    if (clear || restart) begin
      idle_sure <= 1'b0;  idle_3_5 <= 1'b0;
    end else if (measure) begin
      if (pause && level[0] == line_idle) idle_sure <= 1'b1;
      if (flip) idle_3_5 <= 1'b0;
      else if (level[0] == line_idle && rounded >= 7'd3 && rounded <= 7'd5) idle_3_5 <= 1'b1;
    end
  end

  // Manchester has an edge in the middle of every bit. A pulse of 2 units goes from one middle to the next, so the number of
  // 1-unit pulses between two such pulses is even. Noise and other codes break this about every second time.
  reg       after_2;                   // there was a 2-unit pulse and only 1-unit pulses since ...
  reg       some_1, odd_1;             // ... at least one of them; an odd number of them
  reg       broken;                    // a 2-unit pulse after an odd number
  reg [1:0] good_2;                    // 2-unit pulses after 2, 4, 6 ... short ones, up to 3
  always @(posedge clk) begin
    if (clear || restart) begin
      after_2 <= 1'b0;  broken <= 1'b0;  good_2 <= 2'd0;
    end else if (measure) begin
      if (rounded >= 7'd3)      after_2 <= 1'b0;
      else if (rounded == 7'd2) after_2 <= 1'b1;
      if (rounded == 7'd2 && after_2 && odd_1) broken <= 1'b1;
      if (rounded == 7'd2 && after_2 && some_1 && !odd_1 && good_2 != 2'd3) good_2 <= good_2 + 2'd1;
    end
    if (measure) begin
      some_1 <= rounded != 7'd2;
      odd_1  <= rounded != 7'd2 && !odd_1;
    end
  end
  assign runs_1_2   = line_coded && (line_idle ? max_low : max_high) == 4'd2 && good_2 == 2'd3 && !broken && !idle_3_5 &&
                      best < FRAMES_NEEDED;
  wire idle_now = flip ? level[0] : line_idle;
  wire forget   = clear || restart || flip || watch_start;

  always @(posedge clk)
    if (clear) line_idle <= 1'b1;
    else if (flip) line_idle <= level[0];

  // A frame that is one long pulse up to its stop bit is a break (LIN, DMX512) if that pulse goes on for 12 units, and
  // bad if it ends earlier. `held` until then: neither.
  reg  [5:0] held;
  wire       is_break = rounded >= BREAK_UNITS;                // the pulse that ends in this clock is long enough
  always @(posedge clk)
    if (clear || restart) break_seen <= 1'b0;
    else if ((measure || (watch && judge && chg[0])) && held[watch ? watch_frame : 3'd3] && is_break) break_seen <= 1'b1;

  reg  [2:0] best_index;               // the shortest length that had the longest run of good frames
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
      wire      hold = at_end[f] && !stop_good && units == {2'd0, LAST};    // no edge since the frame started

      assign in_frame[f] = running;
      assign at_start[f] = bits == 4'd0;
      assign all_read[f] = !running || bits > data_bits;
      assign at_end[f] = running && judging && strobe && bits == LAST;
      assign beats[f]  = good && streak == best && best != 4'hF;
      assign reaches[f] = good && more == best;
      assign ties[f]   = reaches[f] && INDEX < best_index;

      always @(posedge clk) begin
        if (clear || watch_start) begin
          running <= 1'b0;  bits <= 0;  streak <= 0;  held[f] <= 1'b0;
        end else begin
          if (chg[0] && step) begin
            held[f] <= 1'b0;
            if (held[f] && !is_break) streak <= 0;
          end
          if (restart || flip) begin
            running <= 1'b0;  bits <= 0;  streak <= 0;
          end
          if (at_end[f]) begin
            running <= 1'b0;  bits <= 0;
            if (hold) held[f] <= 1'b1;
            else      streak <= stop_good ? more : 4'd0;
          end else if (running && judging && strobe && !restart && !flip)
            bits <= bits + 4'd1;
          if (start) begin
            running <= 1'b1;  bits <= 0;
          end
        end
      end
    end
  endgenerate

  // The bits of the 11-bit trial, except the stop bit, give the parity: always the same if the last one is a parity bit.
  reg        odd;                      // of the frame under way
  reg  [3:0] same_parity;              // good frames in a row with the parity `parity_odd`
  always @(posedge clk) begin
    if (chg[0]) begin if (!in_frame[4] || restart || flip) odd <= 1'b0; end
    else if (strobe) odd <= odd ^ level[0];                    // starts at 0 with each frame; the start bit is a 0
    if (forget) same_parity <= 0;
    else if (listen && at_end[4]) begin
      parity_odd  <= odd;
      same_parity <= !stop_good ? 4'd0 : (odd != parity_odd || same_parity == 0) ? 4'd1 :
                     (same_parity == 4'hF) ? 4'hF : same_parity + 4'd1;
    end
  end
  assign parity_steady = same_parity >= FRAMES_NEEDED;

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
  // wrongly. So a tie with 11 is 11, unless 10, what nearly every sender uses, is in it too.
  wire [3:0] length = (has11 && !has10) ? 4'd11 : {1'b0, best_index} + 4'd7;
  assign frame_length = (best >= FRAMES_NEEDED) ? length : 4'd0;

  // ==== watching: is every frame what the loaded receiver takes it for? ====
  // UART: every edge on the grid of the loaded bit time, the stop bit and the parity right, and the byte that the receiver
  // delivered the same as the one read here. The two sample differently: here every edge sets the timing right again.
  reg  [7:0] got_r, byte_r;
  reg        got_now, status_now;      // registered: the engine's logic in front of these is long
  reg        stopped, same;            // the latest frame ended well; its byte agreed
  reg        bad;                      // clocked: something is wrong with the burst under way, or it is not whole
  reg        late;                     // clocked: since the clock's edge the data moved where it must hold still

  wire       edge_w     = watch && judge && is_uart && chg[0];
  wire       off_grid_w = edge_w && (rounded == 7'd0 || (!pause && !near));
  wire       start_w    = edge_w && !in_frame[watch_frame] && in[0] != line_idle;
  wire       end_w      = watch && is_uart && at_end[watch_frame];
  wire       end_good   = stop_good && (prog != P_UART_PARITY || odd == want_odd);
  // a break is neither good nor bad; the program with parity does not take one for a break
  wire       hold_w     = prog == P_UART_RX && !stop_good && units == {3'd0, watch_frame} + 6'd6;
  wire       no_break   = edge_w && prog == P_UART_RX && held[watch_frame] && !is_break;
  wire       uart_pass  = start_w && stopped && same && !off_grid_w;
  wire       uart_fail  = off_grid_w || no_break || (start_w && stopped && !same) || (end_w && !end_good && !hold_w);
  wire [7:0] differs    = (got_r ^ byte_r) & (8'hFF >> (4'd8 - data_bits));

  always @(posedge clk) begin
    got_now <= got;  status_now <= got_status;
    if (got) got_r <= got_byte;
    // the data bits: every strobe in a frame but those of the start bit, the parity bit and the stop bit
    if (strobe && !at_start[watch_frame] && !all_read[watch_frame]) byte_r <= {byte_r[6:0], level[0]};
    if (watch_start || start_w) begin
      stopped <= 1'b0;  same <= 1'b0;
    end else begin
      if (end_w) stopped <= end_good;
      if (got_now) same <= differs == 8'd0 && all_read[watch_frame];
    end
  end

  // SPI, I2C: the clocks between two gaps are whole bytes, at the speed measured, and the data moves only in the half of
  // the clock in which it may; for I2C that is while the clock is low, except for START and STOP.
  wire       ci        = clock_is_b;                           // the clock input; the data input is d
  wire       nine      = prog == P_CLOCKED9;
  wire       edge_c    = watch && judge && is_sync && chg[ci];
  wire       restarts  = nine && start_seen[ci] && nines[ci];
  wire       whole     = nine ? nines[ci] : burst[ci][3:0] == 4'd0;
  wire       burst_end = edge_c && long_pulse[ci] && burst[ci] != 0 && !bad;
  wire       breaks    = edge_c && !long_pulse[ci] && (much_shorter[ci] || (late && !restarts));
  always @(posedge clk) begin
    if (watch_start) begin
      bad <= 1'b1;  late <= 1'b0;
    end else begin
      if (edge_c && long_pulse[ci]) bad <= 1'b0;
      else if (breaks)              bad <= 1'b1;
      late <= (late && !chg[ci]) || ((nine || !data_falling) ? add_high[d] : add_low[d]);
    end
  end

  // CAN: what the receiver says at the end of a frame
  wire       can_end   = watch && judge && prog == P_CAN && got_now && status_now;
  wire       can_good  = got_r[1:0] == 2'b01;

  wire       pass   = uart_pass || (burst_end && whole) || (can_end && can_good);
  wire       fail   = uart_fail || (burst_end && !whole) || (breaks && !bad) || (can_end && !can_good);
  // SPI words of other lengths are received too, they only never make it `known`
  wire       strike = fail && !(burst_end && !nine);
  wire [4:0] enough = is_uart ? KNOWN_FRAMES : KNOWN_BURSTS;
  reg  [4:0] count;                    // good ones in a row
  reg  [3:0] strikes;

  always @(posedge clk) begin
    if (clear || watch_start) begin
      count <= 0;  strikes <= 0;
    end else if (fail) begin
      count <= 0;
      if (strike && strikes != 4'hF) strikes <= strikes + 4'd1;
    end else if (pass) begin
      if (count != 5'd31) count <= count + 5'd1;
      if (count + 5'd1 >= enough) strikes <= 0;
    end else if (silent && count > enough) count <= enough;   // 17 ms with nothing: before sending, confirm again
  end

  assign good_enough = watch && count >= enough;
  assign confirmed   = watch && count == 5'd31;
  assign failed      = watch && strikes == 4'hF;

`ifdef FORMAL
`ifndef CLEAN
  // What is kept in registers so that nothing has to wait for it is what it stands for. Checked in every proof with this
  // module but the bounded one on a clean signal (CLEAN), which it would slow down.
  reg f_cleared = 1'b0, f_still = 1'b0;                      // cleared once; no edge was counted in the clock before
  always @(posedge clk) begin
    f_cleared <= f_cleared || clear;
    f_still   <= f_cleared && !listen && !clear;
  end
  always @(posedge clk) if (f_cleared) begin
    assert (full == {width[1] == SAT, width[0] == SAT});
    assert (spent == {edges[1] == DECIDE_EDGES, edges[0] == DECIDE_EDGES});
    if (silent) assert (has_edges == (total >= {1'b0, MIN_EDGES}));
    if (f_still) assert (clocked == |candidate && clock_is_b == (candidate[1] && (!candidate[0] || edges[1] > edges[0])));
    if (unit_r >= 20'd4) begin
      assert (unit_r == SAT ? sub <= 20'd1 : sub < unit_r);
      assert (half_up == ({sub, 1'b0} >= {1'b0, unit_r}));
      assert (near == ((half_up ? unit_r - sub : sub) <= (unit_r >> 2)));
    end
  end
`endif
`endif

`ifdef DETECT_PROOF
  `include "detect_timing_proof.vh"
`endif
endmodule
