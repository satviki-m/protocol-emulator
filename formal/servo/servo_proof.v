// Program-level proof: the servo pulse generator (programs/servo_tx.sm) on the real engine RTL, for every position value,
// any host timing and any tick pattern.
//
// Spec, in ticks: the engine takes a byte v on the first tick on which it is idle and one is offered. The output is high
// for exactly 521 + 2*v ticks from the next tick, then low for 8209 ticks, then the engine is idle again. It is low at
// all other times.
`default_nettype none
`include "table.vh"
module servo_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, LOAD = 1, BASE = 2, BASEW = 3, FINE = 4, F = 5, F2 = 6, S1 = 7, S2 = 8, S3 = 9, S4 = 10,
             COARSE = 11, C = 12, C2 = 13, LOW = 14, LOWW = 15, LOWN = 16;
  localparam [13:0] LOW_TICKS = 14'd8209;

  wire             pop, sck;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;
  wire [7:0]       sh;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0), .pulse_long(8'd0), .pulse_timeout(8'd0), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .sck(sck), .state(state), .c0(c0), .c1(c1), .dwell_o(dwell), .sh_o(sh));

  // ---------- monitor ----------
  reg        busy = 1'b0;
  reg [13:0] t = 14'd0;             // ticks since the byte was taken
  reg [7:0]  v = 8'd0;
  wire [13:0] high = 14'd521 + {5'd0, v, 1'b0};
  always @(posedge clk)
    if (!rst_n) begin
      busy <= 1'b0; t <= 14'd0;
    end else if (tick) begin
      if (pop) begin busy <= 1'b1; t <= 14'd0; v <= tx_data; end
      else if (busy) begin
        t <= t + 14'd1;
        if (t == high + LOW_TICKS) busy <= 1'b0;
      end
    end

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  wire [13:0] lo = {10'd0, v[3:0]}, hi = {10'd0, v[7:4]}, d = {9'd0, dwell}, n0 = {10'd0, c0}, n1 = {10'd0, c1};
  wire [3:0]  pass = (state == LOWN) ? 4'd15 - c1 : 4'd0 - c1;      // which of the 16 passes of the low time
  wire [13:0] pass_start = high + 14'd2 + {10'd0, pass} * 14'd513;

  always @* if (!first) begin
    // the spec
    assert (sck == (busy && t >= 1 && t <= high));
    assert (pop == (rst_n && tick && tx_valid && !busy));
`ifndef SPEC_ONLY
    // the time at which each state is, as a function of its counters (what induction needs)
    case (state)
      IDLE:    assert (!busy && dwell == 0);
      LOAD:    assert (busy && dwell == 0 && t == 0 && sh == v);
      BASE:    assert (busy && dwell == 0 && t == 1 && sh == v && c0 == 0);
      BASEW:   assert (busy && sh == v && t == 14'd2 + (14'd15 - n0) * 14'd32 + 14'd31 - d);
      FINE:    assert (busy && dwell == 0 && t == 14'd514 && sh == v && c1 == v[3:0]);
      F:       assert (busy && dwell == 0 && sh == v && n1 <= lo && t == 14'd515 + 14'd2 * (lo - n1));
      F2:      assert (busy && dwell == 0 && sh == v && n1 < lo && t == 14'd516 + 14'd2 * (lo - n1 - 14'd1));
      S1:      assert (busy && dwell == 0 && t == 14'd516 + 14'd2 * lo && sh == (v >> 1));
      S2:      assert (busy && dwell == 0 && t == 14'd517 + 14'd2 * lo && sh == (v >> 2));
      S3:      assert (busy && dwell == 0 && t == 14'd518 + 14'd2 * lo && sh == (v >> 3));
      S4:      assert (busy && dwell == 0 && t == 14'd519 + 14'd2 * lo && sh == (v >> 4));
      COARSE:  assert (busy && dwell == 0 && t == 14'd520 + 14'd2 * lo && sh == (v >> 4) && c1 == v[7:4]);
      C:       assert (busy && dwell == 0 && n1 <= hi && t == 14'd521 + 14'd2 * lo + 14'd32 * (hi - n1));
      C2:      assert (busy && dwell <= 30 && n1 < hi && t == 14'd522 + 14'd2 * lo + 14'd32 * (hi - n1 - 14'd1) + 14'd30 - d);
      LOW:     assert (busy && dwell == 0 && t == high + 14'd1 && c0 == 0 && c1 == 0);
      LOWW:    assert (busy && t == pass_start + (14'd15 - n0) * 14'd32 + 14'd31 - d);
      LOWN:    assert (busy && dwell == 0 && c0 == 0 && t == pass_start + 14'd512);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock and the value 16 always offered
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h10);
    if (!first) assume (rst_n);
  end
`endif
endmodule
