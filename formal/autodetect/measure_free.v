// Stands in for src/detect_measure.v: every output is free, so what is proved of autodetect.v holds for anything the
// measurement could report. It keeps only this: the results hold still once listening has ended (proved of the real one
// in formal/detect_measure). In return it checks what formal/known takes for granted when a receiver is judged.
`default_nettype none
module detect_measure (
    input  wire        clk, clear, run, watch_start, watch, judge,
    input  wire [2:0]  prog,
    input  wire [2:0]  watch_frame,
    input  wire [3:0]  data_bits,
    input  wire        want_odd,
    input  wire [19:0] load_unit,
    input  wire        got, got_status,
    input  wire [7:0]  got_byte,
    input  wire        a, b,
    output wire        decide, clocked, clock_is_b, idle_a, idle_b,
    output wire        line_idle,
    output wire        data_changes_high, data_changes_low, data_falling, data_edges_ge4, nine_bits,
    output wire [19:0] clock_half, unit,
    output wire [3:0]  frame_length,
    output wire        on_grid, low_le9,
    output wire        can_shape, line_coded,
    output wire [2:0]  lead,
    output wire        short_low, parity_steady, parity_odd,
    output wire        eleven_bits, runs_1_2, pulse_cells, two_wire, break_seen,
    output wire        good_enough, confirmed, failed
);
  (* anyseq *) wire [3:0]  verdict;
  (* anyseq *) wire [43:0] any;
  (* anyseq *) wire [19:0] any_unit;
  (* anyseq *) wire [4:0]  more;                               // only looked at when the signatures are compared
  assign {eleven_bits, runs_1_2, pulse_cells, two_wire, break_seen} = more;
  assign {decide, good_enough, confirmed, failed} = verdict;
  assign {clocked, clock_is_b, idle_a, idle_b, line_idle, data_changes_high, data_changes_low, data_falling,
          data_edges_ge4, on_grid, low_le9, can_shape, line_coded, lead, frame_length,
          clock_half, short_low, parity_odd, parity_steady, nine_bits} = any;
  assign unit = any_unit;

  reg        past = 1'b0, was_clear, was_run, was_start, was_watch;
  reg [43:0] was_any;
  reg [4:0]  was_more;
  reg [19:0] was_unit;
  reg [30:0] was_loaded;
  wire       is_uart = prog == 3'd4 || prog == 3'd6;
  always @(posedge clk) begin
    past <= 1'b1;  was_clear <= clear;  was_run <= run;  was_start <= watch_start;  was_watch <= watch;
    was_any <= any;  was_more <= more;  was_unit <= any_unit;  was_loaded <= {prog, watch_frame, data_bits, want_odd, load_unit};
  end
  always @* if (past && !was_clear && !was_run) begin
    assume (any[43:2] == was_any[43:2]);
    if (!was_watch) assume (nine_bits == was_any[0]);
    if (!was_watch && !was_start) assume (more == was_more);
    if (!was_start) assume (any_unit == was_unit && parity_steady == was_any[1]);
  end
  always @* assume (frame_length == 0 || (frame_length >= 4'd7 && frame_length <= 4'd12));
  always @* if (past) begin
    if (watch_start) begin
      assert (prog == 1 || prog == 2 || prog == 3 || prog == 4 || prog == 6);
      if (prog == 1 || prog == 2) assert (clocked && clock_half >= 20'd8);
      if (is_uart) begin
        assert (data_bits >= 4'd5 && data_bits <= 4'd8 && load_unit >= 20'd16 && load_unit != 20'hFFFFF);
        assert (watch_frame == data_bits + (prog == 6 ? 4'd3 : 4'd2) - 4'd7);
        assert (prog != 6 || data_bits == 4'd8);
      end
    end
    if (is_uart && watch) assert (judge);
    if (watch) begin                                           // starts in the clock after watch_start; nothing changes
      assert (was_start || was_watch);
      assert (was_loaded == {prog, watch_frame, data_bits, want_odd, load_unit});
    end
  end
endmodule
