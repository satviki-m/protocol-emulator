// Program-level proof: the SPI masters for long messages (programs/spi_master_long_mode0.sm to mode3.sm) on the real engine
// RTL, for every host traffic, every MISO waveform and every tick pattern. variant.vh (written by run.sh) sets CPOL, CPHA.
//
// Spec:
//   * a command byte N = 1..15 (its low 4 bits) is followed by N message bytes; 0 ends the message;
//   * CS goes low with the first byte of a message and high only at the end of it, then for 4 ticks at least; it stays low
//     between bytes and between chunks;
//   * a byte takes 72 ticks: 4 to set up, then exactly 8 clock pulses of 4 + 4 ticks, then 4; SCK is at CPOL otherwise;
//   * MOSI has bit 7 first, and holds each bit from 4 ticks before the edge that samples it to 4 ticks after;
//   * one byte comes back for each, MISO at the 8 sampling edges (CPOL = CPHA: rising, else falling).
`default_nettype none
`include "table.vh"
`include "variant.vh"
module spi_long_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
  localparam IDLE = 0, CMD = 1, COUNT = 2, WAIT = 3, LOAD = 4, SHIFT = 5, SAMPLE = 6, DONE = 7, NEXT = 8, END = 9;
  wire             pop, line, sck, cs_n, rx_push;
  wire [7:0]       rx_data, rx, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd1), .crc_poly(16'h0001), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .sck(sck), .cs_n(cs_n), .rx_push(rx_push), .rx_data(rx_data), .rx_o(rx), .sh_o(sh),
      .state(state), .c0(c0), .c1(c1), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  localparam COMMAND = 0, DECODE = 1, BYTE = 2, MOVE = 3, CLOSE = 4;       // what the host or the wire is waiting for
  reg [2:0] mode = COMMAND;
  reg [6:0] k = 7'd0;                       // ticks since the last byte was taken, or since CS went high
  reg [3:0] left = 4'd0;                    // bytes of the chunk still to finish
  reg       open = 1'b0;                    // CS is low
  reg [7:0] data = 8'd0, read = 8'd0;
  always @(posedge clk)
    if (!rst_n) begin mode <= COMMAND; k <= 7'd0; left <= 4'd0; open <= 1'b0; end
    else if (tick) begin
      k <= k + 7'd1;
      case (mode)
        COMMAND: if (tx_valid) begin mode <= DECODE; left <= tx_data[3:0]; k <= 7'd0; end
        DECODE:  if (k == 7'd1) begin
                   mode <= left == 0 ? CLOSE : BYTE; k <= 7'd0;
                   if (left == 0) open <= 1'b0;
                 end
        BYTE:    if (tx_valid) begin mode <= MOVE; data <= tx_data; open <= 1'b1; k <= 7'd0; end
        MOVE:    begin
                   if (k[2:0] == 3'd7 && k <= 7'd63) read <= {read[6:0], miso};
                   if (k == 7'd71) begin mode <= left == 1 ? COMMAND : BYTE; left <= left - 4'd1; end
                 end
        default: if (k == 7'd3) mode <= COMMAND;
      endcase
    end

  wire [6:0] t     = k - 7'd4;              // in the 64 ticks of the clock pulses: bit t[5:3], second half when t[2]
  wire       clock = mode == MOVE && k >= 7'd4 && k < 7'd68;
  wire [3:0] sent  = 4'd8 - c0;             // bits put on MOSI
  wire [8:0] mask  = (9'd1 << (state == SHIFT ? sent - 4'd1 : sent)) - 9'd1;

  always @* if (!first) begin
    // the spec
    assert (cs_n == !open);
    assert (sck == ((clock && t[2] != CPHA) ^ CPOL));
    if (clock) assert (line == data[~t[5:3]]);
    if (mode == MOVE && k >= 7'd68) assert (line == data[0]);
    assert (pop == (rst_n && tick && tx_valid && (mode == COMMAND || mode == BYTE)));
    assert (rx_push == (rst_n && tick && mode == MOVE && k == 7'd67));
    if (rx_push) assert (rx_data == read);
`ifndef SPEC_ONLY
    case (state)
      IDLE:    assert (mode == COMMAND && !open && dwell == 0);
      CMD:     assert (mode == DECODE && k == 0 && sh[3:0] == left && dwell == 0);
      COUNT:   assert (mode == DECODE && k == 1 && c1 == left && dwell == 0);
      WAIT:    assert (mode == BYTE && left != 0 && c1 == left && dwell == 0);
      LOAD:    assert (mode == MOVE && open && left != 0 && c1 == left && dwell <= 3 && k == 7'd3 - dwell && sh == data && c0 == 8);
      SHIFT:   assert (mode == MOVE && open && left != 0 && c1 == left && dwell <= 3 && c0 <= 7 && k == {sent, 3'd0} - 7'd1 - dwell
                       && sh == data << sent && ((rx ^ read) & mask[7:0]) == 0);
      SAMPLE:  assert (mode == MOVE && open && left != 0 && c1 == left && dwell <= 3 && c0 <= 7 && k == {sent, 3'd0} + 7'd3 - dwell
                       && sh == data << sent && ((rx ^ read) & mask[7:0]) == 0);
      DONE:    assert (mode == MOVE && open && left != 0 && c1 == left - 4'd1 && dwell <= 3 && k == 7'd71 - dwell);
      NEXT:    assert (mode == COMMAND && open && dwell == 0);
      END:     assert (mode == CLOSE && !open && dwell <= 3 && k == 7'd3 - dwell);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, 0x01 always offered (a chunk of one byte, and the byte), any MISO
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h01);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  reg second = 1'b0;                        // a message of two bytes, then its end
  always @(posedge clk) if (tick && mode == MOVE && k == 7'd71) second <= 1'b1;
  always @* begin
    if (!first) assume (rst_n);
    assume (tick && tx_valid && !miso && tx_data == (second && mode == COMMAND ? 8'h00 : 8'h02));
    cover (second && rx_push && open);
    cover (second && mode == CLOSE);
  end
`endif
endmodule
