// Program-level proof: the DMX512 transmitter (programs/dmx_tx.sm) on the real engine RTL, for every command and data
// byte, any host timing and any tick pattern.
//
// Spec, in ticks of 0.5 us (8 to a bit), counted from the tick on which a byte is taken (`line` idles high):
//   * a command byte with 0 in its low 4 bits: from tick 3 the line is low for 352 ticks (176 us, the BREAK), then high
//     for the mark after break; the next command is taken no sooner than 388 ticks after this one (MAB at least 16 us)
//   * a command byte N = 1..15 takes nothing from the line; the next N bytes taken are sent as slots
//   * a slot: start bit (low) on ticks 0..7, then 8 bits LSB first, then two stop bits (high, 16 ticks); the next byte
//     is taken no sooner than 89 ticks after this one
//   * each byte is taken on the first tick it can be; the line is high at all other times
`default_nettype none
`include "table.vh"
module dmx_tx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, CMD = 1, D0 = 2, BRK = 3, LOW = 4, MAB = 5, WAIT = 6, START = 7, DATA = 8, STOP = 9;
  wire             pop, line;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;
  wire [7:0]       sh;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .state(state), .c0(c0), .c1(c1), .sh_o(sh), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // ---------- monitor ----------
  localparam NONE = 3'd0, COUNT = 3'd1, BREAK = 3'd2, WAITB = 3'd3, FRAME = 3'd4;
  reg [2:0] mode = NONE;
  reg [8:0] k = 9'd0;                       // ticks since the last byte was taken
  reg [3:0] left = 4'd0;                    // data bytes still to finish
  reg [7:0] byte_q = 8'd0;
  wire      takes = mode == NONE || mode == WAITB;
  always @(posedge clk)
    if (!rst_n) begin mode <= NONE; k <= 9'd0; left <= 4'd0; end
    else if (tick) begin
      if (pop && mode == NONE) begin mode <= tx_data[3:0] == 4'd0 ? BREAK : COUNT; left <= tx_data[3:0]; k <= 9'd0; end
      else if (pop) begin mode <= FRAME; byte_q <= tx_data; k <= 9'd0; end
      else if (!takes) begin
        k <= k + 9'd1;
        if (mode == COUNT && k == 9'd1) mode <= WAITB;
        if (mode == BREAK && k == 9'd386) mode <= NONE;
        if (mode == FRAME && k == 9'd87) begin mode <= left == 4'd1 ? NONE : WAITB; left <= left - 4'd1; end
      end
    end

  wire [8:0] bit_at = k - 9'd8;
  wire       want = mode == BREAK ? !(k >= 9'd3 && k <= 9'd354)
                  : mode == FRAME ? (k <= 9'd7 ? 1'b0 : k <= 9'd71 ? byte_q[bit_at[5:3]] : 1'b1)
                  : 1'b1;

  wire [3:0] sent = 4'd7 - c0;              // in DATA: the data bit on the line
  wire [8:0] in_dwell = {4'd0, dwell};

  always @* if (!first) begin
    // the spec
    assert (line == want);
    assert (pop == (rst_n && tick && tx_valid && takes));
`ifndef SPEC_ONLY
    case (state)
      IDLE:    assert (mode == NONE && dwell == 0);
      CMD:     assert ((mode == BREAK || mode == COUNT) && k == 0 && sh[3:0] == left && dwell == 0
                       && (mode == BREAK) == (left == 0));
      D0:      assert ((mode == BREAK || mode == COUNT) && k == 1 && c1 == left && dwell == 0 && (mode == BREAK) == (left == 0));
      BRK:     assert (mode == BREAK && k == 2 && c0 == 11 && dwell == 0);
      LOW:     assert (mode == BREAK && c0 <= 10 && k == 9'd3 + (9'd10 - {5'd0, c0}) * 9'd32 + 9'd31 - in_dwell);
      MAB:     assert (mode == BREAK && k == 9'd386 - in_dwell);
      WAIT:    assert (mode == WAITB && left != 0 && c1 == left && dwell == 0);
      START:   assert (mode == FRAME && left != 0 && c1 == left && dwell <= 7 && k == 9'd7 - in_dwell && sh == byte_q && c0 == 8);
      DATA:    assert (mode == FRAME && left != 0 && c1 == left && dwell <= 7 && c0 <= 7
                       && k == 9'd8 + {5'd0, sent} * 9'd8 + 9'd7 - in_dwell && sh == (byte_q >> (sent + 4'd1)));
      STOP:    assert (mode == FRAME && left != 0 && c1 == left - 4'd1 && dwell <= 15 && k == 9'd87 - in_dwell);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, and the same byte always offered (as command and as data)
  always @* begin
    assume (tick && tx_valid && tx_data == `TXV);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: a data byte is sent
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h01);
    if (!first) assume (rst_n);
    cover (mode == FRAME && k == 9'd87);
  end
`endif
endmodule
