// Program-level proof: the UART 8N1 receiver (programs/uart_rx.sm) on the real engine RTL, for ANY input waveform and
// ANY tick pattern.
//
// Spec, in ticks, with k counted from the tick at which the receiver, hunting for a start bit, first sees the line low
// (one bit = 8 ticks):
//   k = 3             the line must still be low, otherwise it was a glitch: back to hunting
//   k = 11 + 8*i      data bit i (i = 0..7) is read, one tick before the middle of the bit
//   k = 76            middle of the stop bit. High: the byte is delivered, first bit read in bit 7 (so bit-reversed).
//                     Low: framing error, nothing is delivered
// Hunting resumes on the next tick after a glitch or a good stop bit, and after the line has gone high again following a
// framing error. The `line` pin is low from a framing error until the next good start bit, and high otherwise.
`default_nettype none
`include "table.vh"
module uart_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire rxd,
    output wire       rx_push_o,      // for uart_rx_cover.v
    output wire [7:0] rx_data_o,
    output wire       line_o
);
  localparam IDLE = 0, START = 1, WAIT = 2, DATA = 3, STOP = 4, PUSH = 5, ERR = 6;

  wire             rx_push, line, pop;
  wire [7:0]       rx_data, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(rxd), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .dwell_o(dwell), .rx_o(rx_o));
  assign rx_push_o = rx_push;
  assign rx_data_o = rx_data;
  assign line_o = line;

  // ---------- monitor ----------
  localparam HUNT = 2'd0, FRAME = 2'd1, BROKEN = 2'd2;
  reg [1:0] mode = HUNT;
  reg [6:0] k = 7'd0;               // in a frame: k of the last tick
  reg [7:0] sampled = 8'd0;         // the data bits read, the newest in bit 0
  reg       flag = 1'b0;            // framing error not yet cleared

  wire [6:0] kn = k + 7'd1;         // k of the current tick
  wire sample_now = mode == FRAME && kn >= 7'd11 && kn <= 7'd67 && kn[2:0] == 3'd3;      // 11, 19, ... 67

  always @(posedge clk)
    if (!rst_n) begin
      mode <= HUNT; k <= 7'd0; sampled <= 8'd0; flag <= 1'b0;
    end else if (tick) begin
      case (mode)
        HUNT: if (!rxd) begin mode <= FRAME; k <= 7'd0; end
        FRAME: begin
          k <= kn;
          if (kn == 7'd3) begin if (rxd) mode <= HUNT; else flag <= 1'b0; end
          if (sample_now) sampled <= {sampled[6:0], rxd};
          if (kn == 7'd76) begin
            if (rxd) mode <= HUNT;
            else begin mode <= BROKEN; flag <= 1'b1; end
          end
        end
        default: if (rxd) mode <= HUNT;
      endcase
    end

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  always @* if (!first) begin
    // the spec
    assert (rx_push == (rst_n && tick && mode == FRAME && kn == 7'd76 && rxd));
    if (rx_push) assert (rx_data == sampled);
    assert (line == !flag);
    assert (!pop);
    // where in the frame each state is (also what induction needs)
    assert (rx_o == sampled);
    case (state)
      IDLE:    assert (mode == HUNT && dwell == 0);
      START:   assert (mode == FRAME && dwell <= 2 && {2'd0, dwell} + k == 7'd2);
      WAIT:    assert (mode == FRAME && dwell <= 7 && {2'd0, dwell} + k == 7'd10 && c0 == 8);
      DATA:    assert (mode == FRAME && c0 <= 7 && dwell <= 7 && {2'd0, dwell} + k == 7'd74 - {c0, 3'd0});
      STOP:    assert (mode == FRAME && k == 7'd75 && dwell == 0);
      PUSH:    assert (mode == HUNT && dwell == 0);
      ERR:     assert (mode == BROKEN && flag && dwell == 0);
      default: assert (0);
    endcase
  end
endmodule
