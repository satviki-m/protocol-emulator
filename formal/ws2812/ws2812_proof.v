// Program-level proof: the LED strip transmitters (programs/ws2812_tx.sm and sk6812_tx.sm) on the real engine RTL, for
// every byte sequence, any host timing and any tick pattern.
//
// Spec, in ticks: the engine takes a byte on the first tick on which it is idle and one is offered. From the next tick the
// byte goes out MSB first, each bit three phases: high and the bit for PHASE ticks each, then low for LOWT ticks. The line is
// low at all other times.
`default_nettype none
`include "table.vh"
`include "phase.vh"
module ws2812_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, LOAD = 1, HIGH = 2, DATA = 3, LOW = 4;
  localparam [6:0] P = `PHASE, L = `LOWT, BITT = 2 * P + L;

  wire             pop, line;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire [7:0]       sh;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0), .pulse_long(8'd0), .pulse_timeout(8'd0), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .state(state), .c0(c0), .dwell_o(dwell), .sh_o(sh));

  // ---------- monitor ----------
  reg       busy = 1'b0;            // a byte is taken and not yet finished
  reg       before = 1'b0;          // the tick on which it was taken
  reg [2:0] n = 3'd0;               // the bit on the wire
  reg [6:0] p = 7'd0;               // the tick within the bit
  reg [7:0] byte_q = 8'd0;
  always @(posedge clk)
    if (!rst_n) begin
      busy <= 1'b0; before <= 1'b0; n <= 3'd0; p <= 7'd0;
    end else if (tick) begin
      if (pop) begin busy <= 1'b1; before <= 1'b1; byte_q <= tx_data; end
      else if (before) begin before <= 1'b0; n <= 3'd0; p <= 7'd0; end
      else if (busy) begin
        if (p != BITT - 7'd1) p <= p + 7'd1;
        else begin p <= 7'd0; n <= n + 3'd1; if (n == 3'd7) busy <= 1'b0; end
      end
    end

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  wire data_bit = byte_q[3'd7 - n];
  wire [3:0] sent = {1'b0, n};

  always @* if (!first) begin
    // the spec
    assert (line == (busy && !before && (p < P || (p < 2 * P && data_bit))));
    assert (pop == (rst_n && tick && tx_valid && !busy));
`ifndef SPEC_ONLY
    // where in the byte each state is (also what induction needs)
    case (state)
      IDLE:    assert (!busy && !before && dwell == 0);
      LOAD:    assert (busy && before && dwell == 0 && sh == byte_q && c0 == 8);
      HIGH:    assert (busy && !before && p < P && {2'd0, dwell} == P - 7'd1 - p && sh == (byte_q << sent) && c0 == 4'd8 - sent);
      DATA:    assert (busy && !before && p >= P && p < 2 * P && {2'd0, dwell} == 2 * P - 7'd1 - p
                       && sh == (byte_q << (sent + 4'd1)) && c0 == 4'd7 - sent);
      LOW:     assert (busy && !before && p >= 2 * P && p < BITT && {2'd0, dwell} == BITT - 7'd1 - p
                       && sh == (byte_q << (sent + 4'd1)) && c0 == 4'd7 - sent);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock and a byte always offered
  always @* begin
    assume (tick && tx_valid);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: with a byte always offered and a tick every clock, a second byte is reached
  reg again = 1'b0;
  always @(posedge clk) if (pop && !first) again <= 1'b1;
  always @* begin
    assume (tick && tx_valid && tx_data == 8'hA5);
    if (!first) assume (rst_n);
    cover (again && pop);
  end
`endif
endmodule
