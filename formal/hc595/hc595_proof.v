// Program-level proof: the shift-register output chain (programs/hc595_tx.sm) on the real engine RTL, for every byte
// sequence, any host timing and any tick pattern.
//
// Spec, at the pins (a 74HC595 takes `line` on each rising edge of `sck` and shows it on each rising edge of `cs`):
//   * the first byte of an update is the number N of bytes (its low 4 bits; 0 means 16) and is not sent
//   * each of the N bytes gives exactly 8 rising clock edges, MSB first, and `line` holds while the clock is high
//   * the latch rises only after all N bytes are out, and the next update starts only after the latch
`default_nettype none
`include "table.vh"
module hc595_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, LEN = 1, WAIT = 2, FIRST = 3, BIT = 4, CLK = 5, END = 6, NEXT = 7, PULL = 8, LATCH = 9;

  wire             pop, line, sck, cs_n;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;
  wire [7:0]       sh;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0), .pulse_long(8'd0), .pulse_timeout(8'd0), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .sck(sck), .cs_n(cs_n), .state(state), .c0(c0), .c1(c1), .dwell_o(dwell), .sh_o(sh));

  // ---------- monitor ----------
  localparam NONE = 2'd0, WANT = 2'd1, SHIFT = 2'd2;
  reg [1:0] mode = NONE;            // no update / count taken / shifting a byte
  reg [4:0] left = 5'd0;            // bytes of this update not yet taken
  reg [3:0] nbit = 4'd0;            // clock edges seen for the current byte
  reg [7:0] byte_q = 8'd0;
  reg       sck_q = 1'b0, cs_q = 1'b0, line_q = 1'b0;

  wire rise  = sck && !sck_q;
  wire latch = cs_n && !cs_q;
  wire [3:0] edges = nbit + {3'd0, rise};          // including one that is visible now
  wire [1:0] now = latch ? NONE : mode;

  always @(posedge clk) begin
    sck_q <= sck; cs_q <= cs_n; line_q <= line;
    if (!rst_n) begin
      mode <= NONE; left <= 5'd0; nbit <= 4'd0; sck_q <= 1'b0; cs_q <= 1'b0;
    end else begin
      nbit <= edges;
      if (latch) mode <= NONE;
      if (pop && now == NONE) begin mode <= WANT; left <= (tx_data[3:0] == 0) ? 5'd16 : {1'b0, tx_data[3:0]}; end
      else if (pop) begin mode <= SHIFT; byte_q <= tx_data; nbit <= 4'd0; left <= left - 5'd1; end
    end
  end

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  // the monitor starts from the reset pins (reset lasts at least one clock edge)
  reg in_reset = 1'b1;
  always @(posedge clk) in_reset <= !rst_n;

  wire [3:0] count = sh[3:0];
  wire [4:0] wanted = (count == 0) ? 5'd16 : {1'b0, count};

  always @* if (!first && !in_reset) begin
    // the spec
    if (rise)  assert (mode == SHIFT && nbit < 8 && line == byte_q[3'd7 - nbit[2:0]]);
    if (latch) assert (mode == SHIFT && left == 0 && nbit == 8);
    if (sck && sck_q) assert (line == line_q);
    if (pop && now == SHIFT) assert (nbit == 8 && left != 0);
`ifndef SPEC_ONLY
    // where in the update each state is (also what induction needs)
    case (state)
      IDLE:    assert (mode == NONE && !sck && !cs_n);
      LEN:     assert (mode == WANT && left == wanted && !sck && !cs_n && !latch);
      WAIT:    assert (mode == WANT && left == wanted && !sck && !cs_n && !latch);
      FIRST:   assert (mode == SHIFT && !sck && !cs_n && !latch && edges == 0 && sh == byte_q && c0 == 8
                       && left <= 15 && c1 == left[3:0] + 4'd1);
      PULL:    assert (mode == SHIFT && !sck && !cs_n && !latch && edges == 0 && sh == byte_q && c0 == 8
                       && left <= 14 && c1 == left[3:0] + 4'd1);
      BIT:     assert (mode == SHIFT && !sck && !cs_n && !latch && c0 >= 1 && c0 <= 8 && edges == 4'd8 - c0
                       && sh == (byte_q << (4'd9 - c0)) && line == byte_q[c0[2:0] - 3'd1] && left <= 15 && c1 == left[3:0] + 4'd1);
      CLK:     assert (mode == SHIFT && sck && !cs_n && !latch && c0 <= 7 && edges == 4'd8 - c0
                       && sh == (byte_q << (4'd8 - c0)) && line == byte_q[c0[2:0]] && left <= 15 && c1 == left[3:0] + 4'd1);
      END:     assert (mode == SHIFT && !sck && !cs_n && !latch && edges == 8 && left <= 15 && c1 == left[3:0]);
      NEXT:    assert (mode == SHIFT && !sck && !cs_n && !latch && edges == 8 && left <= 15 && left != 0 && c1 == left[3:0]);
      LATCH:   assert (!sck && cs_n && (latch ? (mode == SHIFT && left == 0 && nbit == 8) : mode == NONE));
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
  // non-vacuity: an update of two bytes is latched
  reg [1:0] bytes = 2'd0;
  always @(posedge clk) if (!rst_n) bytes <= 2'd0; else if (pop && now != NONE && bytes != 3) bytes <= bytes + 2'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h02);
    if (!first) assume (rst_n);
    cover (latch && bytes == 2);
  end
`endif
endmodule
