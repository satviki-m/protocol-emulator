// Stands in for src/detect_measure.v: every output is free in every clock, so what is proved of autodetect.v holds for
// anything the measurement could report.
`default_nettype none
module detect_measure (
    input  wire        clk, clear, run, watch_start, watch, judge,
    input  wire [1:0]  kind,
    input  wire [2:0]  watch_frame,
    input  wire        a, b,
    output wire        decide, clocked, clock_is_b, idle_a, idle_b,
    output wire        line_idle,
    output wire        data_changes_high, data_changes_low, data_falling, data_edges_ge4, nine_bits,
    output wire [19:0] clock_half, unit,
    output wire [3:0]  frame_length,
    output wire        on_grid, low_le9,
    output wire        can_shape, line_coded,
    output wire [2:0]  lead,
    output wire        confirmed,
    output wire        short_low
);
  (* anyseq *) wire [63:0] any;
  assign {decide, clocked, clock_is_b, idle_a, idle_b, line_idle, data_changes_high, data_changes_low, data_falling,
          data_edges_ge4, nine_bits, on_grid, low_le9, can_shape, line_coded, confirmed, lead, frame_length,
          clock_half} = any[42:0];
  assign unit = any[62:43];
  assign short_low = any[63];
endmodule
