// Program-level proof: the NEC infrared receiver (programs/nec_rx.sm) on the real engine RTL, for every input waveform,
// every tick pattern, every PULSE_LONG and every PULSE_TIMEOUT of at least 6, assuming only that each level lasts at
// least 4 ticks.
//
// Spec, on the input as the ticks see it:
//   * a low burst of at least PULSE_LONG ticks starts a frame; a shorter one is ignored
//   * after the leader gap, each gap between two bursts is one bit: 1 if it lasted at least PULSE_LONG ticks
//   * every 8th bit gives one result byte, the first bit in bit 7
//   * a gap over PULSE_TIMEOUT ticks ends the frame and gives one marker byte: 8 minus the bits left over
//   * a leader gap or a burst over PULSE_TIMEOUT ticks abandons the frame with no marker
`default_nettype none
`include "table.vh"
module nec_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso
);
  localparam IDLE = 0, LEADM = 1, CHECK = 2, LSPACE = 3, MARK = 4, SPACE = 5, MEAS = 6, BIT = 7, BYTE = 8, END = 9;
  (* anyconst *) reg [7:0] pulse_long;
  (* anyconst *) reg [7:0] pulse_timeout;
  always @* assume (pulse_timeout >= 8'd6);
  wire             rx_push;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;                            // every state of this program has dwell 0

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(1'b1), .match_byte(8'h00), .match_mask(8'hFF),
      .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .rx_o(rx), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // ticks between edges of the input, counted as the specification counts a width (it stops at 255)
  reg       prev = 1'b1;            // the input one clock ago
  reg       had_edge = 1'b0;
  reg [7:0] t = 8'd0;               // ticks since the last edge
  reg [7:0] lastw = 8'd0;           // the length of the level that ended last
  wire      edge_now = miso != prev;
  wire      rise = edge_now && miso, fall = edge_now && !miso;
  wire [7:0] t_next = (tick && t != 8'hFF) ? t + 8'd1 : t;
  always @(posedge clk) begin
    prev <= miso;
    if (!rst_n) begin t <= 8'd0; lastw <= 8'd0; had_edge <= 1'b0; end
    else if (edge_now) begin lastw <= t_next; t <= 8'd0; had_edge <= 1'b1; end
    else t <= t_next;
  end
  // assumption: after the first edge, each level lasts at least 4 ticks
  always @* if (!first && rst_n && edge_now && had_edge) assume (t_next >= 8'd4);

  // engine registers, for the induction invariants (connected in run.sh)
  wire       s_q;
  wire [7:0] s_t, s_w;

  localparam WAIT = 3'd0, LEAD = 3'd1, LGAP = 3'd2, BURST = 3'd3, GAP = 3'd4;
  reg [2:0] where = WAIT;
  reg [2:0] n = 3'd0;               // bits of the current byte
  reg [7:0] byte_q = 8'd0;          // the bits received, newest in bit 0
  reg       want = 1'b0;            // a data byte is due
  wire      late = t >= pulse_timeout;
  wire      bit_end = tick && where == GAP && !miso;
  wire      frame_end = rst_n && tick && where == GAP && miso && late;
  wire      new_bit = lastw_now >= pulse_long;
  wire [7:0] lastw_now = fall ? t_next : lastw;
  always @(posedge clk)
    if (!rst_n) begin where <= WAIT; n <= 3'd0; byte_q <= 8'd0; want <= 1'b0; end
    else begin
      if (rx_push) want <= 1'b0;
      if (tick)
        case (where)
          WAIT:  if (!miso) where <= LEAD;
          LEAD:  if (miso) where <= ((rise ? t_next : lastw) >= pulse_long) ? LGAP : WAIT;
          LGAP:  if (!miso) begin where <= BURST; n <= 3'd0; end else if (late) where <= WAIT;
          BURST: if (miso) where <= GAP; else if (late) where <= WAIT;
          GAP:   if (!miso) begin where <= BURST; byte_q <= {byte_q[6:0], new_bit}; n <= n + 3'd1; if (n == 3'd7) want <= 1'b1; end
                 else if (late) where <= WAIT;
          default: ;
        endcase
    end

  wire [3:0] left = 4'd8 - {1'b0, n};
  wire [2:0] n_before = n - 3'd1;

  always @* if (!first) begin
    // the spec
    if (rx_push) assert (frame_end ? !want && rx_data == {4'd0, left} : want && rx_data == byte_q);
    if (frame_end) assert (rx_push);
    if (rst_n && bit_end) assert (!want);
`ifndef SPEC_ONLY
    assert (s_q == prev && s_t == t && s_w == lastw && dwell == 0);
    if (where == LGAP || where == BURST || where == GAP || (where == LEAD && prev)) assert (had_edge);
    if (state != MEAS) assert (rx == byte_q);
    case (state)
      IDLE:    assert ((where == WAIT || (where == LEAD && had_edge && !prev && t <= 1)) && !want);
      LEADM:   assert (where == LEAD && (!prev || t == 0) && !want);
      CHECK:   assert (had_edge && prev && t <= 1 && where == (lastw >= pulse_long ? LGAP : WAIT) && !want);
      LSPACE:  assert (where == LGAP && (prev || t == 0) && c0 == 8 && !want);
      // (after a result byte the burst may already be over, but no tick has passed since)
      MARK:    assert ((where == BURST || (where == GAP && prev && t == 0)) && (!prev || t == 0) && c0 == left && !want);
      SPACE:   assert (had_edge && where == GAP && (prev || t == 0) && c0 == left && !want);
      MEAS:    assert (had_edge && where == BURST && !prev && t <= 1 && c0 == 4'd8 - {1'b0, n_before} && want == (n == 0)
                       && byte_q == {rx[6:0], lastw >= pulse_long});
      BIT:     assert (had_edge && where == BURST && !prev && t <= 2 && c0 == (n == 0 ? 4'd0 : left) && want == (n == 0));
      BYTE:    assert (had_edge && where == BURST && !prev && t <= 3 && n == 0 && c0 == 8 && !want);
      END:     assert (had_edge && (prev || t == 0) && (where == WAIT || (where == LEAD && !prev)) && !want);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants, a fixed input so that the search is a simulation: a tick every clock and short thresholds. A burst of
  // noise, a repeat code, then a frame of 0, 1, 0, 0, 1, 0, ... bits and silence.
  reg [8:0] cyc = 9'd0;
  always @(posedge clk) cyc <= cyc + 9'd1;
  wire [4:0] j = cyc[4:0] - 5'd18;          // cyc - 82, modulo 32
  wire bits = (j >= 5'd4 && j < 5'd12) || (j >= 5'd16 && j < 5'd20) || j >= 5'd24;
  wire wave = cyc < 9'd4 ? 1'b1 : cyc < 9'd8 ? 1'b0 : cyc < 9'd16 ? 1'b1 :                  // noise
              cyc < 9'd24 ? 1'b0 : cyc < 9'd30 ? 1'b1 : cyc < 9'd35 ? 1'b0 : cyc < 9'd66 ? 1'b1 :       // repeat code
              cyc < 9'd74 ? 1'b0 : cyc < 9'd82 ? 1'b1 : cyc < 9'd178 ? bits : cyc < 9'd186 ? 1'b0 : 1'b1;
  always @* begin
    assume (tick && miso == wave && pulse_long == 8'd6 && pulse_timeout == 8'd12);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: a frame of one bit is reported (short thresholds keep the trace short)
  reg got = 1'b0;
  always @(posedge clk) if (bit_end && rst_n) got <= 1'b1;
  always @* begin
    assume (tick && pulse_long == 8'd5 && pulse_timeout == 8'd6);
    if (!first) assume (rst_n);
    cover (frame_end && got);
  end
`endif
endmodule
