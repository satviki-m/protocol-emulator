// What the detector's measurement (src/detect_measure.v) never does, whatever its controller and the two wires do, and
// (CLEAN) that on a clean signal it finds the right bit time. The inputs are as the glitch filter leaves them.
`default_nettype none
module detect_measure_proof (input wire clk);
  (* anyseq *) wire       clear, run_in, watch_start, watch, judge, a_in, b_in, want_odd, got, got_status;
  (* anyseq *) wire [2:0] prog;
  (* anyseq *) wire [3:0] data_bits;
  (* anyseq *) wire [7:0] got_byte;
  (* anyseq *) wire [19:0] load_unit;
  (* anyseq *) wire [2:0] watch_frame;
  localparam [19:0] SAT = 20'hFFFFF;

`ifdef CLEAN
  // one signal on A whose level changes only on the grid of a bit time T: any T of 4 to 7 clocks, any data
  (* anyconst *) wire [2:0] t;
  (* anyseq *)   wire       bit_next;
  reg [2:0] phase = 0;
  reg       a = 1'b1;
  always @(posedge clk) begin
    phase <= (phase == t - 3'd1) ? 3'd0 : phase + 3'd1;
    if (phase == t - 3'd1) a <= bit_next;
  end
  wire b = 1'b0, run = f_past, watching = 1'b0, starting = 1'b0, wipe = !f_past;
  always @* assume (t >= 3'd4);
`else
  wire a = a_in, b = b_in, run = run_in, watching = watch, starting = watch_start, wipe = clear;
`endif

  wire        decide, clocked, clock_is_b, idle_a, idle_b, line_idle, data_changes_high, data_changes_low, data_falling,
              data_edges_ge4, nine_bits, on_grid, low_le9, can_shape, line_coded, confirmed, good_enough, failed, short_low, parity_steady, parity_odd;
  wire        eleven_bits, runs_1_2, pulse_cells, two_wire, break_seen;
  wire [19:0] clock_half, unit;
  wire [3:0]  frame_length;
  wire [2:0]  lead;

  detect_measure dut (.clk(clk), .clear(wipe), .run(run), .watch_start(starting), .watch(watching), .judge(judge),
      .prog(prog), .watch_frame(watch_frame), .data_bits(data_bits), .want_odd(want_odd), .load_unit(load_unit),
      .got(got), .got_status(got_status), .got_byte(got_byte), .good_enough(good_enough), .failed(failed),
      .short_low(short_low), .parity_steady(parity_steady), .parity_odd(parity_odd), .a(a), .b(b), .decide(decide), .clocked(clocked),
      .clock_is_b(clock_is_b), .idle_a(idle_a), .idle_b(idle_b), .line_idle(line_idle),
      .data_changes_high(data_changes_high), .data_changes_low(data_changes_low), .data_falling(data_falling),
      .data_edges_ge4(data_edges_ge4), .nine_bits(nine_bits), .eleven_bits(eleven_bits), .runs_1_2(runs_1_2),
      .pulse_cells(pulse_cells), .two_wire(two_wire), .break_seen(break_seen), .clock_half(clock_half), .unit(unit),
      .frame_length(frame_length), .on_grid(on_grid), .low_le9(low_le9), .can_shape(can_shape),
      .line_coded(line_coded), .lead(lead), .confirmed(confirmed));

  // internal signals, connected in the .sby script
  (* keep *) wire [19:0] p_sub, p_width0, p_width1;
  (* keep *) wire [22:0] p_total;
  (* keep *) wire [7:0]  p_edges0, p_edges1;
  (* keep *) wire [4:0]  p_count;
  (* keep *) wire [3:0]  p_best;
  (* keep *) wire [2:0]  p_ones;
  (* keep *) wire        p_strobe;
  (* keep *) wire [1:0]  p_level;

  reg f_past = 1'b0, f_past2 = 1'b0;
  always @(posedge clk) f_past2 <= f_past;
  always @(posedge clk) f_past <= 1'b1;
  always @* if (!f_past) assume (wipe);
  always @* if (starting) assume (load_unit >= 20'd16 && load_unit != SAT);       // proved in formal/autodetect
  // the controller is in one state at a time: it never clears, listens and watches in the same clock
  always @* assume (!(wipe && (run || watching || starting)) && !(run && (watching || starting)));

  // the glitch filter in front: a level lasts at least 4 clocks (age: clocks since the last change, up to 4)
  reg       a_q, b_q;
  reg [2:0] age_a = 3'd4, age_b = 3'd4;
  wire      chg_a = f_past && a != a_q, chg_b = f_past && b != b_q;
  always @(posedge clk) begin
    a_q <= a;  b_q <= b;
    age_a <= chg_a ? 3'd1 : age_a == 3'd4 ? 3'd4 : age_a + 3'd1;
    age_b <= chg_b ? 3'd1 : age_b == 3'd4 ? 3'd4 : age_b + 3'd1;
  end
  always @* begin
    if (chg_a) assume (age_a == 3'd4);
    if (chg_b) assume (age_b == 3'd4);
  end

  // the controller listens once after a clear, not on and off
  reg f_ran = 1'b0, f_done = 1'b0, wiped = 1'b0, decided = 1'b0;
  always @(posedge clk) begin
    wiped   <= wipe;
    decided <= !wipe && (decided || (run && decide));
  end
  always @* if (decided) assume (!run);
  always @(posedge clk) begin
    f_ran  <= !wipe && (f_ran || run);
    f_done <= !wipe && (f_done || (f_ran && !run));
  end
  always @* if (f_done) assume (!run);
  // as autodetect.v does it: listening starts in the clock after the clear and ends after the first `decide`
  always @* if (f_past && wiped && !wipe) assume (run);

  // changes of each wire since the last clear
  reg [9:0] seen_a, seen_b;
  always @(posedge clk) begin
    seen_a <= wipe ? 10'd0 : seen_a + {9'd0, chg_a && seen_a != 10'h3FF};
    seen_b <= wipe ? 10'd0 : seen_b + {9'd0, chg_b && seen_b != 10'h3FF};
  end

`ifndef CLEAN                                                  // these are proved without the restrictions of CLEAN
  always @(posedge clk) if (f_past) begin
    // a clear forgets everything that was found
    if ($past(wipe)) assert (unit == SAT && frame_length == 0 && !confirmed && !can_shape && lead == 0);
    // the count of good frames goes up one at a time
    assert (p_count <= $past(p_count) || p_count == $past(p_count) + 5'd1);
    // once listening has ended the results hold still (formal/autodetect relies on it)
    if ($past(!wipe && !run)) begin
      assert ($stable({idle_a, idle_b, line_idle, on_grid, low_le9, can_shape, line_coded, lead, frame_length,
                       short_low, parity_odd}));
      if (!$past(starting)) assert ($stable({unit, parity_steady}));
      if (!$past(watching) && !$past(starting)) assert ($stable({runs_1_2, pulse_cells, two_wire, break_seen}));
      // which input is the clock, and what depends on it, is ready a clock later; autodetect.v uses it 19 clocks later
      if (f_past2 && $past(!wipe && !run, 2)) begin
        assert ($stable({clocked, clock_is_b, data_changes_high, data_changes_low, data_falling, data_edges_ge4, clock_half}));
        if (!$past(watching)) assert ($stable({nine_bits, eleven_bits}));
      end
    end
  end

  always @* if (f_past2) begin
    assert (unit == SAT || unit >= 20'd4);                     // a bit time the engines can run at
    assert (unit == SAT || p_sub < unit);                      // the bit-time counter cannot run past it
    if (unit == SAT) assert (p_sub <= 20'd1);                  // and does not run while the unit is unknown
    if (p_strobe) assert (p_sub + 20'd1 == {1'b0, unit[19:1]});       // sampling is in mid-bit, never at an edge
    assert (frame_length == 0 || (frame_length >= 4'd7 && frame_length <= 4'd12));
    if (p_best < 4'd12) assert (frame_length == 0);            // no length without 12 good frames in a row
    if (confirmed) assert (watching && p_count == 5'd31);     // the gate opens only after 31
    if (decide) assert ({1'b0, seen_a} + {1'b0, seen_b} >= 11'd8);             // no verdict on fewer than 8 changes
    assert (lead == 3'b000 || lead == 3'b001 || lead == 3'b010 || lead == 3'b110);
  end
`endif

`ifdef CLEAN
  // a pulse of exactly one bit time has been measured
  reg [5:0] held = 0;
  reg [1:0] changes = 0;
  reg       one_seen = 1'b0;
  always @(posedge clk) begin
    held <= chg_a ? 6'd1 : held == 6'd63 ? held : held + 6'd1;
    if (chg_a && changes != 2'd3) changes <= changes + 2'd1;
    if (chg_a && changes != 0 && held == {3'd0, t}) one_seen <= 1'b1;
  end
  always @* if (f_past2) begin
    assert (unit == SAT || unit >= {17'd0, t});                // never faster than the signal
    if (one_seen) assert (unit == {17'd0, t});                 // and exactly right once a single bit was seen
  end
  always @* cover (one_seen && unit == 20'd5);
`else
  // what makes the induction go through: the registers agree with the wires
  always @* if (f_past2) begin
    if (!f_ran) assert (p_edges0 == 0 && p_edges1 == 0);       // nothing is counted before it listens
    assert (wiped || f_ran);                                   // it has listened since any earlier clear
    assert (p_total >= {18'd0, p_ones, 2'b00});                // every pulse in the average is 4 clocks or more
    assert (p_total <= {20'd0, p_ones} * {3'd0, SAT});         // and the sum of eight cannot overflow
    assert (seen_a >= {2'd0, p_edges0} && seen_b >= {2'd0, p_edges1});
    if (f_ran && !f_done && !decided && seen_a != 0) assert (p_level[0] == a_q && p_width0 >= {17'd0, age_a});
    if (f_ran && !f_done && !decided && seen_b != 0) assert (p_level[1] == b_q && p_width1 >= {17'd0, age_b});
  end
`endif
endmodule
