// Program-level proof: the PS/2 transmitter (programs/ps2_tx.sm) on the real engine RTL, for every command, host timing
// and tick pattern, and for any device that holds each level of CLOCK for 8 ticks (16 us; the protocol says 30 to 50 us).
//
// Spec (`line` = DATA, `sck` = CLOCK, 1 = let go; ticks of 2 us from the one on which the command is taken):
//   * CLOCK is held low for exactly 68 ticks; DATA goes low on tick 64 and stays low until the first clock pulse;
//   * whenever CLOCK is high after its n-th falling edge, n = 1 to 10, DATA has bit n: the command, least significant bit
//     first, then the low two bits of the host's second byte (parity and 1);
//   * after the 11th falling edge one byte is returned, whose bit 0 is DATA during that pulse (0 = acknowledged);
//   * the next command is taken when CLOCK is high again, and in between both lines are let go.
// Assumed also: the second byte is there when it is needed, and the device holds its acknowledge while CLOCK is low.
`default_nettype none
`include "table.vh"
module ps2_tx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       data_in,
    input wire       clock_in
);
  localparam IDLE = 0, HOLD = 1, HOLD2 = 2, START = 3, FREE = 4, FALL = 5, BIT = 6, RISE = 7, NEXT = 8, LAST = 9,
             ACKH = 10, ACKL = 11, ACK = 12, DONE = 13, END = 14;
  wire             pop, line, sck, rx_push;
  wire [7:0]       rx_data, rx, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(data_in), .miso2(clock_in),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd1), .crc_poly(16'h0001), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .sck(sck), .rx_push(rx_push), .rx_data(rx_data), .rx_o(rx), .sh_o(sh), .state(state),
      .c0(c0), .c1(c1), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // the device's clock, once the engine has let go of it
  reg       was = 1'b1;                     // its last level
  reg [3:0] age = 4'd0;                     // ticks at that level (15: or more)
  reg [3:0] n = 4'd0;                       // falling edges since then (12: or more)
  wire      fall = sck && was && !clock_in;
  wire [3:0] n_now = fall && n != 4'd12 ? n + 4'd1 : n;
  wire [3:0] age_base = clock_in != was ? 4'd0 : age;
  always @(posedge clk)
    if (!rst_n || !sck) begin was <= 1'b1; age <= 4'd0; n <= 4'd0; end
    else begin
      was <= clock_in;
      n   <= n_now;
      age <= (tick && age_base != 4'd15) ? age_base + 4'd1 : age_base;
    end
  always @* if (!first && rst_n && sck && clock_in != was) assume (age >= 4'd8);

  reg       busy = 1'b0, second = 1'b0, answered = 1'b0, ack = 1'b0;
  reg [6:0] k = 7'd0;                       // ticks since the command was taken, up to 68
  reg [9:0] bits = 10'd0;
  wire      ends = rst_n && busy && k == 7'd68 && n == 4'd11 && clock_in && tick;    // the pulse of the acknowledge is over
  always @(posedge clk)
    if (!rst_n) begin busy <= 1'b0; second <= 1'b0; answered <= 1'b0; k <= 7'd0; end
    else begin
      if (tick && busy && k != 7'd68) k <= k + 7'd1;
      if (pop && !busy) begin busy <= 1'b1; second <= 1'b0; answered <= 1'b0; k <= 7'd0; bits[7:0] <= tx_data; end
      if (pop && busy) begin second <= 1'b1; bits[9:8] <= tx_data[1:0]; end
      if (rx_push) answered <= 1'b1;
      if (n == 4'd10 && fall) ack <= data_in;
      if (ends) busy <= 1'b0;
    end
  always @* if (!first) begin
    if (busy && pop) assume (tx_valid);
    if (busy && n == 4'd11 && !clock_in) assume (data_in == ack);
  end

  wire [3:0] nth  = n > 4'd10 ? 4'd9 : n - 4'd1;
  // bits put on DATA so far, from the program's counters
  wire [3:0] p    = c1 == 4'd2 ? 4'd8 - c0 : 4'd10 - c0;
  wire       held = p == 0 ? !line : line == bits[p - 4'd1];
  wire       low  = !was, high = was;

  always @* if (!first) begin
    // the spec
    if (!busy) assert (line && sck);
    if (busy) assert (sck == (k == 7'd68));
    if (busy && !sck) assert (line == (k < 7'd64));
    if (busy && sck && was && clock_in) assert (line == (n == 0 ? 1'b0 : bits[nth]));
    if (rx_push) assert (busy && n_now == 4'd11 && !answered && rx_data[0] == ack);
    if (ends) assert (answered);
    if (pop) assert (rst_n && tick && (!busy || (!second && sck && n == 4'd8)));
`ifndef SPEC_ONLY
    assert (k <= 7'd68 && state <= END);
    case (state)
      IDLE:    assert (!busy && dwell == 0);
      HOLD:    assert (busy && !second && k == 7'd31 - dwell && c1 == 2 && sh == bits[7:0] && !answered);
      HOLD2:   assert (busy && !second && k == 7'd63 - dwell && c1 == 2 && c0 == 8 && sh == bits[7:0] && !answered);
      START:   assert (busy && !second && dwell <= 3 && k == 7'd67 - dwell && c1 == 2 && c0 == 8 && sh == bits[7:0] && !answered);
      default: assert (busy && k == 7'd68 && answered == (state == END || state == DONE));
    endcase
    if (state == FREE)
      assert (dwell <= 3 && age == 4'd3 - dwell && high && n == 0 && c1 == 2 && c0 == 8 && sh == bits[7:0] && !second && !line);
    if (state == FALL || state == BIT || state == RISE) begin
      assert ((c1 == 2 && c0 <= 8 && !second && sh == bits[7:0] >> p) || (c1 == 1 && c0 <= 2 && second));
      if (c1 == 1) assert (p >= 8 && (p > 9 || sh[0] == bits[p]) && (p != 8 || sh[1] == bits[9]));
      assert (held);
    end
    if (state == FALL) assert (dwell == 0 && c0 != 0 && (high ? n == p && age != 0 : n == p + 4'd1 && age == 0));
    if (state == BIT)  assert (dwell <= 1 && low && age == 4'd2 - dwell && n == p && p >= 1);
    if (state == RISE) assert (c0 != 0 && n == p && p >= 1 &&
                               (dwell == 1 ? (low ? age >= 3 : age == 0) : dwell == 0 && (low ? age >= 4 : age <= 1)));
    if (state == NEXT) assert (dwell == 0 && low && age == 3 && c0 == 0 && n == (c1 == 1 ? 4'd8 : 4'd10) && line == bits[n - 4'd1]
                               && c1 <= 1 && second == (c1 == 0));
    if (state == LAST) assert (dwell == 0 && low && age == 4 && c0 == 2 && c1 == 1 && n == 8 && second && line == bits[7] && sh[1:0] == bits[9:8]);
    if (state >= ACKH && state <= END) assert (second && line == bits[9]);
    if (state == ACKH) assert (n == 10 && (dwell == 1 ? (low ? age >= 4 : age == 0) : dwell == 0 && (low ? age >= 5 : age <= 1)));
    if (state == ACKL) assert (dwell == 0 && (high ? n == 10 && age != 0 : n == 11 && age == 0));
    if (state == ACK)  assert (dwell <= 1 && low && n == 11 && age == 4'd2 - dwell && rx[0] == ack);
    if (state == DONE) assert (dwell == 0 && low && n == 11 && age == 3);
    if (state == END)  assert (dwell == 0 && n == 11 && (low ? age >= 4 : age == 0));
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, 0x01 for both bytes, a clock of 10 + 10 ticks, no acknowledge
  reg [4:0] cycle = 5'd0;
  always @(posedge clk) cycle <= (!sck || cycle == 5'd19) ? 5'd0 : cycle + 5'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h01 && data_in && clock_in == (cycle < 5'd10));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  reg [4:0] cycle = 5'd0;
  always @(posedge clk) cycle <= (!sck || cycle == 5'd19) ? 5'd0 : cycle + 5'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == 8'hED && !data_in && clock_in == (cycle < 5'd10));
    if (!first) assume (rst_n);
    cover (ends && answered && !ack);
  end
`endif
endmodule
