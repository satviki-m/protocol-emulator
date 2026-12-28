// Program-level proof: the DHT11/DHT22 reader (programs/dht_rx.sm) on the real engine RTL, for any host timing, every
// input waveform, every tick pattern, every PULSE_LONG and every PULSE_TIMEOUT of at least 6, assuming only that each
// input level lasts at least 4 ticks.
//
// Spec:
//   * a queued byte starts one reading: the line is pulled low for exactly 5141 ticks, then released and left alone
//   * the input then has to go low, high, low (the sensor's answer); after that each high pulse and its falling edge is
//     one bit: 1 if it lasted at least PULSE_LONG ticks
//   * every 8 bits give one result byte, the first bit in bit 7; after 5 bytes the engine is idle again
//   * a level that lasts over PULSE_TIMEOUT ticks ends the reading with one marker byte, the number of bits the byte in
//     progress still lacked
`default_nettype none
`include "table.vh"
module dht_rx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
  localparam IDLE = 0, START = 1, OUTER = 2, HOLD = 3, NEXT = 4, REL = 5, ACKL = 6, ACKH = 7, ACKE = 8, BL = 9, BH = 10,
             MEAS = 11, BIT = 12, BYTE = 13, FAIL = 14;
  (* anyconst *) reg [7:0] pulse_long;
  (* anyconst *) reg [7:0] pulse_timeout;
  always @* assume (pulse_timeout >= 8'd6);
  wire             pop, line;
  wire             rx_push;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(1'b1), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .c1(c1), .rx_o(rx),
      .dwell_o(dwell));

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

  localparam OFF = 4'd0, LOW = 4'd1, RELEASE = 4'd2, W_ACKL = 4'd3, W_ACKH = 4'd4, W_ACKE = 4'd5, W_HIGH = 4'd6, W_LOW = 4'd7;
  `ifdef SPEC_ONLY
  localparam [12:0] START_TICKS = 13'd35;     // the mutants run with the start signal shortened (run.sh)
`else
  localparam [12:0] START_TICKS = 13'd5141;
`endif
  reg [3:0]  where = OFF;
  reg [12:0] k = 13'd0;             // ticks spent in LOW or RELEASE
  reg [2:0]  n = 3'd0;              // bits of the current byte
  reg [2:0]  bytes = 3'd0;          // bytes received
  reg [7:0]  byte_q = 8'd0;
  reg        want = 1'b0;
  reg [1:0]  off = 2'd3;            // ticks since the reading ended (stops at 3, when the next byte must be taken)
  wire       late = t >= pulse_timeout;
  wire       waiting_low = where == W_ACKL || where == W_ACKE || where == W_LOW;
  wire       waiting_high = where == W_ACKH || where == W_HIGH;
  wire       timeout_now = rst_n && tick && late && ((waiting_low && miso) || (waiting_high && !miso));
  wire       bit_end = tick && where == W_LOW && !miso;
  wire       new_bit = (fall ? t_next : lastw) >= pulse_long;
  always @(posedge clk)
    if (!rst_n || where != OFF) off <= rst_n ? 2'd0 : 2'd3;
    else if (tick && off != 2'd3) off <= off + 2'd1;
  always @(posedge clk)
    if (!rst_n) begin where <= OFF; k <= 13'd0; n <= 3'd0; bytes <= 3'd0; byte_q <= 8'd0; want <= 1'b0; end
    else begin
      if (rx_push) want <= 1'b0;
      if (pop) begin where <= LOW; k <= 13'd0; n <= 3'd0; bytes <= 3'd0; end
      else if (timeout_now) where <= OFF;
      else if (tick)
        case (where)
          LOW:     if (k == START_TICKS - 13'd1) begin where <= RELEASE; k <= 13'd0; end else k <= k + 13'd1;
          RELEASE: if (k == 13'd3) where <= W_ACKL; else k <= k + 13'd1;
          W_ACKL:  if (!miso) where <= W_ACKH;
          W_ACKH:  if (miso) where <= W_ACKE;
          W_ACKE:  if (!miso) where <= W_HIGH;
          W_HIGH:  if (miso) where <= W_LOW;
          W_LOW:   if (!miso) begin
                     byte_q <= {byte_q[6:0], new_bit}; n <= n + 3'd1; where <= W_HIGH;
                     if (n == 3'd7) begin want <= 1'b1; bytes <= bytes + 3'd1; if (bytes == 3'd4) where <= OFF; end
                   end
          default: ;
        endcase
    end

  wire [3:0]  left = 4'd8 - {1'b0, n};
  wire [2:0]  n_before = n - 3'd1;
  wire [3:0]  bytes_left = 4'd5 - {1'b0, bytes};
  wire [12:0] pass = (13'd10 - {9'd0, c1}) * 13'd514;
  wire        level_ok_low = prev || t == 0;        // waiting for low: any low is new
  wire        level_ok_high = !prev || t == 0;

  always @* if (!first) begin
    // the spec
    assert (line == (where != LOW));
    if (pop) assert (rst_n && tick && tx_valid && where == OFF);                 // taken only between readings
    if (rst_n && tick && tx_valid && where == OFF && off == 2'd3) assert (pop);  // and then at once
    if (rx_push) assert (timeout_now ? !want && rx_data == {4'd0, left} : want && rx_data == byte_q);
    if (timeout_now) assert (rx_push);
    if (rst_n && bit_end) assert (!want);
`ifndef SPEC_ONLY
    assert (s_q == prev && s_t == t && s_w == lastw);
    if (state != HOLD) assert (dwell <= 3);
    if (where == W_ACKE || where == W_HIGH || where == W_LOW || (where == W_ACKH && prev)) assert (had_edge);
    assert (bytes <= 5);
    if (state != MEAS) assert (rx == byte_q);
    if (where == OFF && state != IDLE)
      assert ((state == MEAS && off == 0) || (state == BIT && off == 1) || (state == BYTE && off == 2) || (state == FAIL && off == 0));
    case (state)
      IDLE:  assert (where == OFF && dwell == 0 && !want);
      START: assert (where == LOW && k == 0 && dwell == 0 && c1 == 10 && n == 0 && bytes == 0 && !want);
      OUTER: assert (where == LOW && dwell == 0 && c0 == 0 && c1 >= 1 && c1 <= 10 && k == 13'd1 + pass && n == 0 && bytes == 0 && !want);
      HOLD:  assert (where == LOW && c1 >= 1 && c1 <= 10 && k == 13'd2 + pass + (13'd15 - {9'd0, c0}) * 13'd32 + 13'd31 - {8'd0, dwell}
                     && n == 0 && bytes == 0 && !want);
      NEXT:  assert (where == LOW && dwell == 0 && c1 <= 9 && k == pass && n == 0 && bytes == 0 && !want);
      REL:   assert (where == RELEASE && k == 13'd3 - {8'd0, dwell} && c1 == 5 && n == 0 && bytes == 0 && !want);
      ACKL:  assert (where == W_ACKL && dwell == 0 && c0 == 8 && c1 == 5 && n == 0 && bytes == 0 && !want);
      ACKH:  assert (where == W_ACKH && dwell == 0 && c0 == 8 && c1 == 5 && n == 0 && bytes == 0 && level_ok_high && !want);
      ACKE:  assert (where == W_ACKE && dwell == 0 && c0 == 8 && c1 == 5 && n == 0 && bytes == 0 && level_ok_low && !want);
      // (after a result byte the next pulse may already have begun, but no tick has passed since)
      BL:    assert ((where == W_HIGH || (where == W_LOW && prev && t == 0)) && dwell == 0 && c0 == left && c1 == bytes_left
                     && bytes <= 4 && level_ok_high && !want);
      BH:    assert (had_edge && where == W_LOW && dwell == 0 && c0 == left && c1 == bytes_left && bytes <= 4 && level_ok_low && !want);
      MEAS:  assert (had_edge && dwell == 0 && !prev && t <= 1 && c0 == 4'd8 - {1'b0, n_before} && want == (n == 0)
                     && byte_q == {rx[6:0], lastw >= pulse_long} && c1 == 4'd5 - {1'b0, bytes - {2'd0, n == 0}}
                     && (n == 0 ? bytes >= 1 && where == (bytes == 5 ? OFF : W_HIGH) : bytes <= 4 && where == W_HIGH));
      BIT:   assert (had_edge && dwell == 0 && !prev && t <= 2 && c0 == (n == 0 ? 4'd0 : left) && want == (n == 0)
                     && c1 == 4'd5 - {1'b0, bytes - {2'd0, n == 0}}
                     && (n == 0 ? bytes >= 1 && where == (bytes == 5 ? OFF : W_HIGH) : bytes <= 4 && where == W_HIGH));
      BYTE:  assert (had_edge && dwell == 0 && !prev && t <= 3 && n == 0 && c0 == 8 && c1 == bytes_left && bytes >= 1
                     && where == (bytes == 5 ? OFF : W_HIGH) && !want);
      FAIL:  assert (where == OFF && dwell == 0 && !want);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants
  // a fixed stimulus, so that the search is a simulation: a tick every clock, short thresholds, a byte always offered, and
  // the sensor's answer from clock 45 on (8 clocks a level, the bits alternating between 6 and 10)
  reg [8:0] cyc = 9'd0;
  always @(posedge clk) cyc <= cyc + 9'd1;
  wire [8:0] a = cyc - 9'd45;
  wire wave = cyc < 9'd20 ? 1'b1 : cyc < 9'd36 ? 1'b0 : cyc < 9'd45 ? 1'b1 : a < 9'd8 ? 1'b0 : a < 9'd16 ? 1'b1 : (a[4] ? a[3:0] >= 4'd10 : a[3:0] >= 4'd6);
  always @* begin
    assume (tick && tx_valid && miso == wave && pulse_long == 8'd8 && pulse_timeout == 8'd20);
    if (!first) assume (rst_n);
  end
`endif
endmodule
