// "Known" is never wrong: whatever is on the two wires, noise included, the detector calls a protocol known only while
// the latest frames obeyed that protocol's rules, and takes it back in the clock after a frame breaks one.
//
// The rules are written here a second time, from the protocols and not from src/detect_measure.v. Each rule set turns the
// wires into `good` (a frame ended that obeyed all rules) and `broken` (a rule was broken). `run` counts the good ones
// since the last broken rule (the first of them may have begun before that). Proved, for every signal, every bit time and every setting:
//   UART          known -> the latest 15 or more frames: 1 stop bit, right parity, every edge within a quarter bit of the
//                 grid of the loaded bit time, and the byte the receiver delivered is the byte on the wire.
//                 Between two frames the line may be held at the other level for 12 bits or more (a break: LIN, DMX512),
//                 which counts as neither good nor broken; held past the stop bit for less than that is broken
//   SPI, clocked  known -> the latest 4 or more bursts: whole bytes, no clock pulse under 3/4 of the shortest, and the data
//                 still in the half of the clock in which it is sampled
//   I2C           known -> the same with 9 clocks per byte, and data moving while SCL is high only for START and STOP
//   CAN           known -> the latest 4 or more frames had the right checksum and no stuffing error, as the receiver reports
//                 (that its report is right is proved in formal/can_rx)
// The transmit gate's `confirmed` means 31 instead. autodetect_proof.v proves the rest: `known` also needs a signature
// that matched the measured features, and its receiver loaded and running.
//
// The state before watching starts is free: the proof does not depend on how the measurement came out.
`default_nettype none
module known_proof (input wire clk);
  localparam [2:0] CLOCKED = 1, CLOCKED9 = 2, CAN = 3, UART = 4, PARITY = 6;
  localparam [19:0] SAT = 20'hFFFFF;
  (* anyconst *) wire [2:0]  prog;
  (* anyconst *) wire [3:0]  data_bits;
  (* anyconst *) wire        want_odd;
  (* anyconst *) wire [19:0] load_unit;
  (* anyseq *)   wire        judge, a, b, got, got_status;
  (* anyseq *)   wire [7:0]  got_byte;
  wire is_uart = prog == UART || prog == PARITY;
  wire is_sync = prog == CLOCKED || prog == CLOCKED9;
  wire nine    = prog == CLOCKED9;

  // as autodetect.v drives it: one clock of watch_start, then watching, with everything that was loaded held still
  reg  began = 1'b0;                          // watching
  always @(posedge clk) began <= 1'b1;
  wire [2:0] watch_frame = data_bits + (prog == PARITY ? 4'd3 : 4'd2) - 4'd7;
  always @* begin
    assume (prog != 0 && prog != 5 && prog != 7);
    if (is_uart) assume (data_bits >= 5 && data_bits <= 8 && load_unit >= 4 && load_unit != SAT);
    if (prog == PARITY) assume (data_bits == 8);
  end

  wire        clocked, clock_is_b, line_idle, data_falling, good_enough, confirmed, failed;
  wire [19:0] half, unit;
  detect_measure dut (.clk(clk), .clear(1'b0), .run(1'b0), .watch_start(!began), .watch(began), .judge(judge),
      .prog(prog), .watch_frame(watch_frame), .data_bits(data_bits), .want_odd(want_odd), .load_unit(load_unit),
      .got(got), .got_status(got_status), .got_byte(got_byte), .a(a), .b(b), .clocked(clocked), .clock_is_b(clock_is_b),
      .line_idle(line_idle), .data_falling(data_falling), .clock_half(half), .unit(unit),
      .good_enough(good_enough), .confirmed(confirmed), .failed(failed));

  // internal signals, connected in the .sby script: only for the invariants that make the induction go through
  (* keep *) wire [19:0] p_sub, p_width0, p_width1;
  (* keep *) wire [5:0]  p_units;
  (* keep *) wire [1:0]  p_candidate;
  (* keep *) wire [7:0]  p_edges0, p_edges1;
  (* keep *) wire [1:0]  p_level, p_pending, p_start;
  (* keep *) wire [4:0]  p_count, p_burst18_0, p_burst18_1;
  (* keep *) wire [5:0]  p_in_frame, p_burst0, p_burst1, p_held;
  (* keep *) wire [3:0]  p_bits0, p_bits1, p_bits2, p_bits3, p_bits4;
  (* keep *) wire        p_bad, p_late, p_stopped, p_same, p_odd, p_got_now, p_status_now;
  (* keep *) wire [7:0]  p_byte, p_got;

  // the glitch filter in front: a level lasts at least 4 clocks
  reg       a_q, b_q;
  reg [2:0] age_a = 3'd4, age_b = 3'd4;
  wire      chg_a = began && a != a_q, chg_b = began && b != b_q;
  always @(posedge clk) begin
    a_q <= a;  b_q <= b;
    age_a <= chg_a ? 3'd1 : age_a == 3'd4 ? 3'd4 : age_a + 3'd1;
    age_b <= chg_b ? 3'd1 : age_b == 3'd4 ? 3'd4 : age_b + 3'd1;
  end
  always @* begin
    if (chg_a) assume (age_a == 3'd4);
    if (chg_b) assume (age_b == 3'd4);
    if (is_uart || is_sync) assume (judge || is_sync);         // only a shared bus is ever not judged
  end

  // ==== UART, from the wire alone ====
  // time since the latest edge, in bits and clocks
  reg  [19:0] phase;
  reg  [5:0]  cells;
  wire        nearer_next = {phase, 1'b0} >= {1'b0, unit};
  wire [6:0]  whole = cells + nearer_next;                     // the pulse in bits, to the nearest
  wire [19:0] off   = nearer_next ? unit - phase : phase;      // and how far it is from that
  wire        on_grid = whole >= 11 || (whole >= 1 && off <= (unit >> 2));
  wire        middle  = !chg_a && phase + 20'd1 == (unit >> 1);        // of a bit; the line has its level a_q
  reg         framing;                                         // in a frame, from its start bit to the middle of its stop bit
  reg  [3:0]  at;                                              // the bit whose middle comes next: 0 is the start bit
  reg  [7:0]  word;
  reg         ones, ended_well, agreed;
  reg         solid;                                           // all bits sampled in this frame are one pulse
  reg         overlong;                                        // ... nor by its stop bit, and none since: a break?
  wire [3:0]  stop_at = data_bits + (prog == PARITY ? 4'd2 : 4'd1);
  wire        begins  = chg_a && !framing && a != line_idle;
  wire        at_stop = framing && middle && at == stop_at;
  wire        stop_ok = a_q == line_idle && (prog != PARITY || ones == want_odd);
  wire        may_break = prog == UART && solid && a_q != line_idle;
  reg         rx_now;                                          // the receiver delivered `rx` in the clock before
  reg  [7:0]  rx;
  wire [7:0]  mask = 8'hFF >> (4'd8 - data_bits);
  always @(posedge clk) begin
    rx_now <= got;
    if (got) rx <= got_byte;
    if (!began) begin
      phase <= 0;  cells <= 0;  framing <= 0;  at <= 0;  ended_well <= 0;  agreed <= 0;
      solid <= 0;  overlong <= 0;
    end else begin
      solid    <= begins || (solid && !(chg_a && at != 0));
      overlong <= (at_stop && may_break) || (overlong && !chg_a);
      if (chg_a) begin phase <= 20'd1;  cells <= 0; end
      else if (phase + 20'd1 == unit) begin phase <= 0;  cells <= (cells == 6'd63) ? cells : cells + 6'd1; end
      else phase <= phase + 20'd1;
      if (begins) begin
        framing <= 1'b1;  at <= 0;  ones <= 1'b0;  ended_well <= 0;  agreed <= 0;
      end else begin
        if (framing && middle) begin
          at <= at + 4'd1;
          if (at >= 1 && at <= data_bits) word <= {word[6:0], a_q};
          if (at < stop_at) ones <= ones ^ a_q;
          if (at_stop) begin framing <= 1'b0;  ended_well <= stop_ok; end
        end
        // the byte must come after its last data bit, and before the next frame begins
        if (rx_now) agreed <= (!framing || at > data_bits) && ((rx ^ word) & mask) == 8'd0;
      end
    end
  end
  wire uart_good   = begins && ended_well && agreed && on_grid;
  wire uart_broken = (chg_a && !on_grid) || (at_stop && !stop_ok && !may_break) ||
                     (chg_a && overlong && whole < 12) || (begins && ended_well && !agreed);

  // ==== clocked: SPI and I2C ====
  wire        clk_in = clock_is_b ? b : a, dat_in = clock_is_b ? a : b;
  wire        clk_q  = clock_is_b ? b_q : a_q, dat_q = clock_is_b ? a_q : b_q;
  wire        chg_c  = clock_is_b ? chg_b : chg_a, chg_d = clock_is_b ? chg_a : chg_b;
  reg  [19:0] since_c, since_d;                                // clocks since the latest edge of each
  reg         open_d;                                          // the latest data edge may still belong to the next clock edge
  reg  [3:0]  edges8;                                          // clock edges in this burst, modulo 16 ...
  reg  [4:0]  edges9;                                          // ... and 18, counted afresh from a repeated START
  reg  [1:0]  total;                                           // clock edges in this burst, 3 for more
  reg         any, whole_burst, moved, start;
  wire        gap     = {2'd0, since_c} >= {half, 2'b00};
  wire        short_c = since_c < half - (half >> 2);
  wire [19:0] now_d   = chg_d ? 20'd1 : (since_d == SAT) ? SAT : since_d + 20'd1;
  wire        settled = (open_d || chg_d) && (chg_c || now_d >= (half >> 2));
  wire        skipped = open_d && chg_d;                       // the data edge before this one: judged by the level then
  wire        skip_lv = (chg_c && clock_is_b == 1'b0) ? clk_in : clk_q;
  wire        hold    = nine || !data_falling;                 // the level of the clock at which the data must hold still
  wire        bad_move = (settled && clk_in == hold) || (skipped && skip_lv == hold);
  wire        nines   = edges9 == 5'd2 && total == 2'd3;       // at least one byte: a lone clock pulse is no message
  wire        again   = nine && start && nines;
  wire        done    = nine ? nines : edges8 == 4'd0;
  wire        sync_good   = judge && chg_c && gap && any && whole_burst && done;
  wire        sync_broken = judge && chg_c && (gap ? any && whole_burst && !done : short_c || (moved && !again));
  always @(posedge clk)
    if (!began) begin
      since_c <= 0;  since_d <= 0;  open_d <= 0;  edges8 <= 0;  edges9 <= 0;  total <= 0;  any <= 0;  whole_burst <= 0;  moved <= 0;  start <= 0;
    end else begin
      since_c <= chg_c ? 20'd1 : (since_c == SAT) ? SAT : since_c + 20'd1;
      since_d <= now_d;
      open_d  <= (open_d || chg_d) && !settled;
      moved   <= (moved && !chg_c) || bad_move;
      start   <= !chg_c && (start || (settled && clk_in && !dat_in));
      if (chg_c && judge) begin
        any <= 1'b1;
        if (gap)              begin edges8 <= 4'd1;  edges9 <= 5'd1;  total <= 2'd1;  whole_burst <= 1'b1; end
        else begin
          edges8 <= edges8 + 4'd1;
          if (total != 2'd3) total <= total + 2'd1;
          edges9 <= (start && nines) ? 5'd1 : (edges9 == 5'd17) ? 5'd0 : edges9 + 5'd1;
          if (sync_broken) whole_burst <= 1'b0;
        end
      end
    end

  // ==== CAN: the receiver's verdict on a frame ====
  reg status_now;
  always @(posedge clk) status_now <= got_status;
  wire can_good   = judge && rx_now && status_now && rx[1:0] == 2'b01;
  wire can_broken = judge && rx_now && status_now && rx[1:0] != 2'b01;

  // ==== the claim ====
  wire good   = began && (is_uart ? uart_good   : is_sync ? sync_good   : can_good);
  wire broken = began && (is_uart ? uart_broken : is_sync ? sync_broken : can_broken);
  reg  [5:0] run = 0;                                          // good frames in a row, up to 63
  reg        just_broken = 1'b0;
  always @(posedge clk) begin
    just_broken <= broken;
    if (!began || broken) run <= 0;
    else if (good && run != 6'd63) run <= run + 6'd1;
  end
  always @* if (began) begin
    if (good_enough) assert (run >= (is_uart ? 15 : 4));
    if (confirmed)   assert (run >= 31);
    if (just_broken) assert (!good_enough && !confirmed);
  end

  // ---- what makes the induction go through: both sides have seen the same ----
  wire [3:0] p_bits = watch_frame == 0 ? p_bits0 : watch_frame == 1 ? p_bits1 : watch_frame == 2 ? p_bits2 : watch_frame == 3 ? p_bits3 : p_bits4;
  wire [5:0] p_burst   = clock_is_b ? p_burst1 : p_burst0;
  wire [4:0] p_burst18 = clock_is_b ? p_burst18_1 : p_burst18_0;
  wire [3:0] have = !framing || at > data_bits ? data_bits : at == 0 ? 4'd0 : at - 4'd1;      // data bits read so far
  // Which input is the clock is kept in registers. They have settled when watching starts, as the measurement ended long
  // before: src/detect_measure.v asserts that they are right one clock after the last edge was counted (`f_still`, proved in
  // formal/detect_measure). Nothing is counted while watching, so they stay.
  wire settled_clock = clocked == |p_candidate && clock_is_b == (p_candidate[1] && (!p_candidate[0] || p_edges1 > p_edges0));
  always @* if (began) assert (settled_clock); else assume (settled_clock);
  always @* if (!began) begin
    // autodetect.v loads their programs only when it found a clock, not too fast: proved in formal/autodetect, like all
    // that is assumed here of the settings
    if (is_sync) assume (clocked && half >= 20'd4);
  end
  always @* if (began) begin
    assert (!is_sync || (clocked && half >= 20'd4));
    assert (p_count <= run);
    assert (p_level == {b_q, a_q});
    assert (p_got_now == rx_now && p_status_now == status_now);
    if (rx_now) assert (p_got == rx);
    if (is_uart) begin
      assert (unit == load_unit);
      assert (p_sub == phase && phase < unit && p_units == cells);
      assert (p_in_frame[watch_frame] == framing);
      if (framing) assert (p_bits == at && at <= stop_at);
      if (!framing) assert (p_bits == 0);
      if (framing) assert (cells <= at && (cells + (phase >= (unit >> 1))) <= at);
      if (framing) assert (solid == (cells + (phase >= (unit >> 1)) == at));
      if (prog == UART) assert (p_held[watch_frame] == overlong); else assert (!overlong);
      if (overlong) assert (!framing && !ended_well && a_q != line_idle);
      assert (p_stopped == ended_well && !(framing && ended_well));
      if (framing || ended_well) assert (p_same == agreed);          // else the byte is a leftover, and never used
      if (prog == PARITY && framing) assert (p_odd == ones);
      if (framing || ended_well) assert (((p_byte ^ word) & ~(8'hFF << have)) == 8'd0);
    end
    if (is_sync) begin
      assert ((clock_is_b ? p_width1 : p_width0) == since_c && (clock_is_b ? p_width0 : p_width1) == since_d);
      assert (p_pending[!clock_is_b] == open_d && p_start[clock_is_b] == start);
      assert (p_bad == !whole_burst && p_late == moved && (!p_bad || p_count == 0));
      assert (p_burst[3:0] == edges8 && p_burst18 == edges9 && (p_burst != 0) == any);
      assert (total == (p_burst > 6'd3 ? 6'd3 : p_burst) && (total == 2'd3 || edges9 == total));
      assert (edges9 < 5'd18 && (any || (edges8 == 0 && edges9 == 0 && !whole_burst)));
    end
  end

  // it is not proved for nothing: with a short bit time and a steady clock a good frame of each kind is reached
`ifdef COVER_UART
  always @* begin assume (is_uart && load_unit == 20'd4 && data_bits == 4'd5);  cover (began && good); end
`endif
`ifdef COVER_CLOCKED
  always @* begin
    assume (prog == `COVER_CLOCKED && half == 20'd4 && !clock_is_b && !dat_in && judge && !got && unit == SAT);
    if (began) assume (chg_c == (since_c == (done || !any ? 20'd16 : 20'd4)));
    cover (began && good);
  end
`endif
`ifdef COVER_CAN
  always @* cover (began && prog == CAN && good_enough);
`endif
endmodule
