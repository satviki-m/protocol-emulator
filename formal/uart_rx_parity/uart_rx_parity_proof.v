// Program-level proof: the UART receiver with parity (programs/uart_rx_parity.sm) on the real engine RTL, for any waveform,
// any tick pattern, and even or odd parity.
//
// Spec, in ticks (8 to a bit) counted from the one that sees the line low:
//   * the start bit is checked again on tick 3; a shorter low pulse is ignored;
//   * data bit i is the line on tick 11 + 8i, the parity bit on tick 77, the stop bit on tick 85;
//   * the byte is delivered, once and on tick 85, exactly when the parity is right and the stop bit is high;
//   * otherwise it is dropped, the `line` pin goes low until the next good start bit, and the receiver waits for a high
//     line first.
`default_nettype none
`include "table.vh"
module uart_rx_parity_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso
);
  localparam IDLE = 0, START = 1, WAIT = 2, DATA = 3, COUNT = 4, ZERO = 5, ONE = 6, GAP = 7, STOP = 8, PUSH = 9, BAD = 10, ERR = 11;
  (* anyconst *) wire odd;
  wire             line, rx_push;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire [22:0]      pipe;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'h00), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd1), .crc_poly(16'h0001), .crc_init(16'h0000), .crc_residue({15'd0, odd}), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .line(line), .rx_push(rx_push), .rx_data(rx_data), .rx_o(rx), .state(state), .c0(c0), .dwell_o(dwell), .rx_state_o(pipe));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  reg       frame = 1'b0, wait_high = 1'b0, wrong = 1'b0, flag = 1'b0;
  reg [6:0] k = 7'd0;                       // the next tick is this many after the first low one
  reg [7:0] bits = 8'd0;                    // data bits so far, the last one in bit 0
  wire      take = frame && k >= 7'd11 && k <= 7'd67 && k[2:0] == 3'd3;
  wire      good = frame && k == 7'd85 && !wrong && miso;
  always @(posedge clk)
    if (!rst_n) begin frame <= 1'b0; wait_high <= 1'b0; wrong <= 1'b0; flag <= 1'b0; k <= 7'd0; bits <= 8'd0; end
    else if (tick) begin
      if (wait_high) wait_high <= !miso;
      else if (!frame) begin frame <= !miso; k <= 7'd1; wrong <= 1'b0; bits <= 8'd0; end
      else begin
        k <= k + 7'd1;
        if (k == 7'd3) begin if (miso) frame <= 1'b0; else flag <= 1'b0; end
        if (take) bits <= {bits[6:0], miso};
        if (k == 7'd77 && miso != (^bits ^ odd)) begin wrong <= 1'b1; flag <= 1'b1; end
        if (k == 7'd85) begin
          frame <= 1'b0;
          if (!miso) begin wait_high <= 1'b1; flag <= 1'b1; end
        end
      end
    end

  wire [3:0] have = 4'd8 - c0;              // data bits received
  wire [8:0] mask = (9'd1 << have) - 9'd1;

  always @* if (!first) begin
    // the spec
    assert (rx_push == (rst_n && tick && good));
    if (rx_push) assert (rx_data == bits);
    assert (line == !flag);
`ifndef SPEC_ONLY
    if (frame) assert (!wait_high);
    case (state)
      IDLE:    assert (!frame && !wait_high && dwell == 0);
      START:   assert (frame && dwell <= 2 && k == 7'd3 - dwell && !wrong && bits == 0);
      WAIT:    assert (frame && dwell <= 7 && k == 7'd11 - dwell && !wrong && bits == 0 && c0 == 8 && pipe[21:6] == 0);        // pipe[21:6]: the CRC
      DATA:    assert (frame && dwell <= 7 && c0 <= 7 && k == {have, 3'd0} + 7'd11 - dwell && !wrong
                       && bits <= mask[7:0] && (rx & mask[7:0]) == bits && pipe[21:6] == {15'd0, ^bits});
      COUNT:   assert (frame && dwell == 0 && k == 76 && !wrong && rx == bits && pipe[21:6] == {15'd0, ^bits});
      ZERO:    assert (frame && dwell == 0 && k == 77 && !wrong && rx == bits && !(^bits ^ odd));
      ONE:     assert (frame && dwell == 0 && k == 77 && !wrong && rx == bits && (^bits ^ odd));
      GAP:     assert (frame && dwell <= 6 && k == 7'd84 - dwell && !wrong && rx == bits);
      STOP:    assert (frame && dwell == 0 && k == 85 && !wrong && rx == bits);
      PUSH:    assert (!frame && !wait_high && dwell == 0);
      BAD:     assert (frame && dwell <= 6 && k == 7'd84 - dwell && wrong && flag);
      ERR:     assert (dwell == 0 && flag && ((frame && wrong && k == 85) || wait_high));
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
`define ONE_FRAME
`endif
`ifdef COVER
`define ONE_FRAME
`endif
`ifdef ONE_FRAME
  // for the mutants and the covers: a tick every clock and one frame, with any byte, parity bit and stop bit
  (* anyconst *) wire [7:0] byte_sent;
  (* anyconst *) wire       parity_sent, stop_sent;
  reg  [6:0]  cycle = 7'd0;
  always @(posedge clk) if (!first && cycle != 7'd127) cycle <= cycle + 7'd1;
  wire [15:0] wave = {5'h1F, stop_sent, parity_sent, byte_sent, 1'b0};
  always @* begin
    assume (tick && (first || miso == wave[cycle[6:3]]));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  always @* begin
    assume (!odd);
    cover (rx_push && ^bits);
    cover (frame && k == 7'd85 && wrong && miso);
  end
`endif
endmodule
