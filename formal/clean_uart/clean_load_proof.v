// What clean_uart_proof.v says of the measurement leads to the right receiver, always and in a known time.
//
// The real controller (src/autodetect.v) gets a measurement that is free, except for what is proved there: idle high, no
// clock, pulses on the grid, at most 9 bits low, no NEC leader, 10 bits a frame, a bit time in the window of a standard
// rate; and some low level had 3 bits or more (`line_coded` is 0). Proved, by induction:
//   * it matches the signature "UART" and no other, and loads the UART receiver with 8 data bits and the timing of exactly
//     that rate; 650 clocks after the measurement has ended this is done;
//   * the receiver starts as soon as the line has rested for 10 bits, and not before;
//   * from then on it runs, for as long as no 15 frames are found wrong (clean_watch_proof.v: none is) and the host does
//     not stop it.
`default_nettype none
module detect_measure (                                        // stands in for src/detect_measure.v
    input  wire        clk, clear, run, watch_start, watch, judge,
    input  wire [2:0]  prog, watch_frame,
    input  wire [3:0]  data_bits,
    input  wire        want_odd,
    input  wire [19:0] load_unit,
    input  wire        got, got_status,
    input  wire [7:0]  got_byte,
    input  wire        a, b,
    output wire        decide, clocked, clock_is_b, idle_a, idle_b, line_idle,
    output wire        data_changes_high, data_changes_low, data_falling, data_edges_ge4, nine_bits,
    output wire [19:0] clock_half, unit,
    output wire [3:0]  frame_length,
    output wire        on_grid, low_le9, can_shape, line_coded,
    output wire [2:0]  lead,
    output wire        short_low, parity_steady, parity_odd, good_enough, confirmed, failed,
    output wire        eleven_bits, runs_1_2, pulse_cells, two_wire, break_seen
);
  (* anyseq *)   wire        any_decide, any_good, any_confirmed;
  (* anyconst *) wire [19:0] any_unit, any_half;
  (* anyconst *) wire [13:0] any;
  (* anyconst *) wire [4:0]  more;
  assign {eleven_bits, runs_1_2, pulse_cells, two_wire, break_seen} = more;
  assign decide = any_decide;  assign good_enough = any_good;  assign confirmed = any_confirmed;  assign failed = 1'b0;
  assign unit = any_unit;      assign clock_half = any_half;
  assign {clock_is_b, idle_a, idle_b, data_changes_high, data_changes_low, data_falling, data_edges_ge4, nine_bits,
          can_shape, lead[2:1], short_low, parity_steady, parity_odd} = any;
  assign clocked = 1'b0;  assign line_idle = 1'b1;  assign on_grid = 1'b1;  assign low_le9 = 1'b1;
  assign line_coded = 1'b0;  assign lead[0] = 1'b0;  assign frame_length = 4'd10;
endmodule

module clean_load_proof (input wire clk);
  (* anyseq *) wire       pin_a, pin_b, pin_start, pin_calibrate, host_start, host_stop, host_takes_over;
  (* anyseq *) wire [1:0] tx_request, tx_driving;
  (* anyseq *) wire       rx_empty, rx_overflow, tx_full, rx_push, rx_status;
  (* anyseq *) wire [7:0] rx_head, rx_data;
  reg         past = 1'b0;
  always @(posedge clk) past <= 1'b1;
  wire        matched, loaded;
  wire [3:0]  entry, frame_length;
  wire [19:0] unit;
  autodetect dut (.clk(clk), .rst_n(past), .pin_a(pin_a), .pin_b(pin_b), .pin_start(pin_start),
      .pin_calibrate(pin_calibrate), .host_start(host_start), .host_stop(host_stop), .host_takes_over(host_takes_over),
      .tx_request(tx_request), .tx_driving(tx_driving), .rx_empty(rx_empty), .rx_overflow(rx_overflow),
      .rx_head(rx_head), .tx_full(tx_full), .rx_push(rx_push), .rx_status(rx_status), .rx_data(rx_data),
      .loaded(loaded), .matched(matched), .entry(entry), .unit(unit), .frame_length(frame_length));

  (* keep *) wire [3:0]  p_state, p_index, p_data_bits;        // connected in the .sby script
  (* keep *) wire [4:0]  p_step, p_row;
  (* keep *) wire [2:0]  p_part, p_prog, p_matched_prog;
  (* keep *) wire [15:0] p_period, p_standard_period, p_features;
  (* keep *) wire [23:0] p_quiet, p_needed;
  (* keep *) wire        p_which, p_decide, p_half, p_standard_half, p_uart_rate, p_a, p_inverted, p_falling;
  localparam [3:0] S_CLEAR = 2, S_LISTEN = 3, S_RATES = 4, S_MATCH = 5, S_CHOOSE = 6, S_LOAD = 7, S_WAIT = 8,
                   S_ENABLE = 9, S_RUN = 10;

  // the rate: any row of the table for UARTs, and any bit time inside its window
  (* anyconst *) wire [4:0] rate;
  wire [19:0] lowest, highest;
  wire [15:0] period;
  wire        half, is_can;
  autodetect_rates row (.index(rate), .lowest(lowest), .highest(highest), .half(half), .period(period), .is_can(is_can));
  always @* assume (!is_can && unit >= lowest && unit <= highest);

  // clocks since the measurement ended; from then on the host keeps out
  reg         ended = 1'b0;
  reg  [9:0]  age;
  always @(posedge clk) begin
    ended <= ended || (past && p_state == S_LISTEN && !host_start && !host_stop && p_decide);
    age   <= !ended ? 10'd0 : age == 10'd1023 ? age : age + 10'd1;
  end
  always @* if (ended) assume (!host_start && !host_stop);
  reg  [23:0] rest;                                            // clocks the line has rested since the program was loaded
  always @(posedge clk) rest <= p_state < S_WAIT || !p_a ? 24'd0 : rest + (rest != 24'hFFFFFF);
  wire [23:0] ten_bits = unit * 4'd10;

  wire [8:0]  in_part = p_part == 0 ? {4'd0, p_step} : p_part == 1 ? 9'd2 + p_row * 4'd9 + p_step : 9'd290 + p_step;
  wire [9:0]  due = p_state == S_RATES  ? {5'd0, p_step} :
                    p_state == S_MATCH  ? (p_step == 0 ? 10'd19 : 10'd20 + p_index) :
                    p_state == S_CHOOSE ? 10'd29 :
                    p_part == 3         ? 10'd648 + p_step : 10'd30 + (p_which ? 10'd309 : 10'd0) + in_part;
  always @* if (past) begin
    if (!ended) assert (p_state <= S_LISTEN);
    else begin
      // the claims
      assert (p_state >= S_RATES && p_state <= S_RUN);
      if (age >= 10'd650) assert (p_state >= S_WAIT);
      if (p_state >= S_LOAD) assert (matched && entry == 4'd8 && p_prog == 3'd4 && p_data_bits == 4'd8 && frame_length == 4'd10 &&
                                     p_period == period && p_half == half && !p_inverted && !p_falling);
      if (p_state == S_WAIT && age >= 10'd652) assert (rest <= ten_bits);
      if (p_state == S_ENABLE && p_step == 0) assert (rest >= ten_bits);
      // what makes the induction go through
      if (p_state < S_WAIT) assert (age == due);
      if (p_state == S_RATES) begin
        assert (p_step <= 5'd18);
        if (p_step > rate) assert (p_uart_rate && ({p_standard_period, p_standard_half} == {period, half}));
      end
      if (p_state > S_RATES) assert (p_uart_rate && ({p_standard_period, p_standard_half} == {period, half}));
      if (p_state == S_MATCH) begin
        assert (p_step <= 5'd1 && (p_step == 0 || (p_index <= 4'd8 && !matched)));
        if (p_step != 0) assert ((p_features & 16'h51e3) == 16'h10e2);
        if (p_step != 0) assert (p_features[5]);
      end
      if (p_state == S_CHOOSE) assert (matched && entry == 4'd8 && p_matched_prog == 3'd4);
      if (p_state == S_LOAD) assert (p_part <= 3'd3 && p_step <= (p_part == 1 ? 5'd8 : p_part == 2 ? 5'd18 : 5'd1) &&
                                     (p_part != 3 || p_which));
      if (p_state == S_LOAD && p_part == 0) assert (p_row == 0 || p_which);
      if (p_state >= S_WAIT) assert (age >= 10'd650 && p_needed == ten_bits);
      if (p_state == S_WAIT) assert (p_quiet == rest);
      if (p_state == S_ENABLE) assert (p_step <= 5'd1);
    end
  end
  always @* begin
    cover (past && ended && p_state == S_MATCH && p_index == 4'd8);
  end
endmodule
