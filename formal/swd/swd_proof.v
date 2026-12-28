// Program-level proof: the SWD host bit shifter (programs/swd_master.sm) on the real engine RTL, for every command and data
// byte, any host timing, any tick pattern and any target. The program does not use input 2.
//
// Spec, in ticks, counted from the tick on which a byte is taken; SWCLK = `sck`, low unless stated:
//   * command 0x00 | n (write): the next byte is taken no sooner than tick 5; from that tick, bit i (LSB first, i < n) is
//     on `line` for ticks 1+4i..4+4i and SWCLK is high for the last two of them
//   * `line` is driven only from tick 1 of a write's data byte until that byte is done; at all other times it is released
//   * command 0x80 | n (read): from tick 4 `line` is released with the value 1; bit i has SWCLK high on ticks
//     7+4i and 8+4i, and SWDIO is sampled as SWCLK rises; then one more tick of SWCLK high while the result byte is pushed,
//     which holds the last 8 samples of all reads, the newest in bit 0
//   * n is the low 4 bits of the command (0 means 16); each byte is taken on the first tick it can be
`default_nettype none
`include "table.vh"
module swd_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
  localparam IDLE = 0, CMD = 1, DIR = 2, D1 = 3, D0 = 4, WW = 5, WP = 6, WL = 7, WH = 8, RDS = 9, RL = 10, RH = 11, PUSH = 12;
  wire             pop, line, sck, rx_push;
  wire [ABITS-1:0] state;
  wire [3:0]       c1;
  wire [4:0]       dwell;
  wire [7:0]       sh, rx, rx_data;
  wire [2:0]       drive;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .drive(drive), .sck(sck), .rx_push(rx_push), .rx_data(rx_data), .state(state), .c1(c1), .sh_o(sh), .rx_o(rx),
      .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // ---------- monitor ----------
  localparam NONE = 3'd0, COMMAND = 3'd1, WAITW = 3'd2, WRITE = 3'd3, READ = 3'd4;
  reg [2:0] mode = NONE;
  reg [7:0] k = 8'd0;                       // ticks since the last byte was taken
  reg [7:0] cmd = 8'd0, byte_q = 8'd0, samples = 8'd0;
  wire [4:0] n = cmd[3:0] == 4'd0 ? 5'd16 : {1'b0, cmd[3:0]};
  wire [7:0] last_read = 8'd5 + {1'b0, n, 2'b00};          // the PUSH tick of a read
  wire       takes = mode == NONE || mode == WAITW;
  wire [7:0] w = k - 8'd1, r = k - 8'd5;    // position in the data bits
  wire       sample_now = tick && mode == READ && k >= 8'd6 && k < last_read - 8'd1 && r[1:0] == 2'd1;
  always @(posedge clk)
    if (!rst_n) begin mode <= NONE; k <= 8'd0; samples <= 8'd0; end
    else if (tick) begin
      if (sample_now) samples <= {samples[6:0], miso};
      if (pop && mode == NONE) begin mode <= COMMAND; cmd <= tx_data; k <= 8'd0; end
      else if (pop) begin mode <= WRITE; byte_q <= tx_data; k <= 8'd0; end
      else if (!takes) begin
        k <= k + 8'd1;
        if (mode == COMMAND && k == 8'd3) mode <= cmd[7] ? READ : WAITW;
        if (mode == WRITE && k == {1'b0, n, 2'b00}) mode <= NONE;
        if (mode == READ && k == last_read) mode <= NONE;
      end
    end

  wire want_sck = mode == WRITE ? k >= 8'd1 && w[1] : mode == READ && ((k >= 8'd5 && k < last_read && r[1]) || k == last_read);
  wire [5:0] iw = w[7:2], ir = r[7:2];
  wire [7:0] after_w = byte_q >> ({1'b0, iw} + 7'd1);
  wire [3:0] left_w = cmd[3:0] - iw[3:0], left_r = cmd[3:0] - ir[3:0];

  always @* if (!first) begin
    // the spec
    assert (sck == want_sck);
    assert (pop == (rst_n && tick && tx_valid && takes));
    if (mode == WRITE && k >= 1) assert (line == (iw < 6'd8 ? byte_q[iw[2:0]] : 1'b0));
    if (mode == READ && k >= 4) assert (line);
    assert (drive[0] == (mode == WRITE && k >= 8'd1));     // SWDIO is driven only while bits are written
    if (rst_n) assert (rx_push == (tick && mode == READ && k == last_read - 8'd1));
    if (rx_push) assert (rx_data == samples);
`ifndef SPEC_ONLY
    assert (rx == samples);
    case (state)
      IDLE:    assert (mode == NONE && dwell == 0);
      CMD:     assert (mode == COMMAND && k == 0 && sh == cmd && dwell == 0);
      DIR:     assert (mode == COMMAND && dwell <= 1 && k == 8'd2 - {3'd0, dwell} && c1 == cmd[3:0] && line == cmd[7]);
      D1:      assert (mode == COMMAND && dwell == 0 && k == 8'd3 && c1 == cmd[3:0] && line == cmd[7] && rx[0]);
      D0:      assert (mode == COMMAND && dwell == 0 && k == 8'd3 && c1 == cmd[3:0] && line == cmd[7] && !rx[0]);
      WW:      assert (mode == WAITW && k == 4 && c1 == cmd[3:0] && !cmd[7] && dwell == 0);
      WP:      assert (mode == WRITE && k == 0 && sh == byte_q && c1 == cmd[3:0] && dwell == 0);
      WL:      assert (mode == WRITE && k >= 1 && {1'b0, iw} < {2'b0, n} && dwell <= 1 && w[1:0] == 2'd1 - dwell[1:0]
                       && c1 == left_w && sh == after_w);
      WH:      assert (mode == WRITE && k >= 1 && {1'b0, iw} < {2'b0, n} && dwell <= 1 && w[1:0] == 2'd3 - dwell[1:0]
                       && c1 == left_w - 4'd1 && sh == after_w);
      RDS:     assert (mode == READ && k == 4 && c1 == cmd[3:0] && dwell == 0);
      RL:      assert (mode == READ && k >= 5 && {1'b0, ir} < {2'b0, n} && dwell <= 1 && r[1:0] == 2'd1 - dwell[1:0] && c1 == left_r);
      RH:      assert (mode == READ && k >= 5 && {1'b0, ir} < {2'b0, n} && dwell <= 1 && r[1:0] == 2'd3 - dwell[1:0]
                       && c1 == left_r - 4'd1);
      PUSH:    assert (mode == READ && k == last_read && dwell == 0);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, the same byte always offered, a target that changes SWDIO every 5 clocks
  reg [3:0] cyc = 4'd0;
  always @(posedge clk) cyc <= cyc == 4'd9 ? 4'd0 : cyc + 4'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == `TXV && miso == (cyc < 4'd5));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: a read finishes
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h83);
    if (!first) assume (rst_n);
    cover (rx_push);
  end
`endif
endmodule
