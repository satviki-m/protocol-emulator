// Program-level proof: the I2C master with reads (programs/i2c_master.sm) on the real engine RTL, for every command and
// data byte, any host timing, any tick pattern and ANY behaviour of the two bus inputs (so any device, any clock
// stretching and any stuck line).
//
// Spec, at the pins (line = SDA, sck = SCL, 1 = released):
//   * a command byte's low 4 bits: 0 STOP, 1 START, 2 write (the next byte is the data), 3 read and ACK, 4..15 read and NACK
//   * SDA does not move as SCL rises or while it is high, except: START pulls it low, STOP releases it
//   * write: exactly 9 clock pulses, SDA = data bit 7..0 at the first 8 rising edges and released at the 9th; one result
//     byte = the last 8 sampled levels (bit 0 = the ACK level)
//   * read: exactly 9 clock pulses, SDA released for the first 8 and low (ACK) or released (NACK) for the 9th; one result
//     byte = the 8 sampled levels, first in bit 7
//   * SDA is sampled on the first tick after the rising edge at which SCL reads high (so stretching is honoured)
//   * SCL stays low at least 6 ticks and high at least 4 ticks
//   * a command is finished (all of the above happened) before the next one is taken
`default_nettype none
`include "table.vh"
module i2c_full_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       sda_in,
    input wire       scl_in
);
  localparam INIT = 0, HELD = 1, CMD = 2, D0 = 3, D1 = 4, D2 = 5, P1 = 6, P2 = 7, P3 = 8, S1 = 9, S2 = 10, S3 = 11, S4 = 12,
             WW = 13, WL = 14, B = 15, BR = 16, BH = 17, AK = 18, AKR = 19, AKS = 20, PUSH = 21, END = 22, RD = 23, RL = 24,
             RR = 25, RS = 26, RP = 27, MA = 28, MN = 29, CK = 30, CKH = 31;

  wire             pop, rx_push, line, sck;
  wire [7:0]       rx_data, sh, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(sda_in), .miso2(scl_in),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0), .pulse_long(8'd0), .pulse_timeout(8'd0), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .state(state), .c0(c0), .c1(c1),
      .dwell_o(dwell), .sh_o(sh), .rx_o(rx));

  // ---------- monitor ----------
  localparam NONE = 3'd0, STOP = 3'd1, START = 3'd2, WANT = 3'd3, WRITE = 3'd4, READ = 3'd5;
  reg [2:0] op = NONE;              // the command in hand (WANT: a write whose data byte is still to come)
  reg [3:0] cmd = 4'd0;             // its low 4 bits
  reg [7:0] data_q = 8'd0;          // the byte being written
  reg [3:0] nr = 4'd0;              // rising SCL edges in this command
  reg [7:0] samples = 8'd0;         // sampled SDA levels, newest in bit 0
  reg       waiting = 1'b0;         // SCL has risen and has not yet read high
  reg       pushed = 1'b0;          // the result byte has been handed over
  reg       done = 1'b0;            // the START or STOP edge has happened
  reg [2:0] since = 3'd4;           // ticks since SCL last changed (stops at 7)
  reg       sck_q = 1'b1, line_q = 1'b1;

  wire rise     = sck && !sck_q;
  wire change   = sck != sck_q;
  wire sda_edge = sck && sck_q && line != line_q;
  wire [3:0] edges    = nr + {3'd0, rise};
  wire       waiting_now = waiting || rise;
  wire       done_now = done || sda_edge;
  wire [2:0] since_now = change ? 3'd0 : since;
  wire       nack     = cmd != 4'd3;
  wire       finished = op == NONE || ((op == START || op == STOP) && done_now) || ((op == WRITE || op == READ) && edges == 9 && pushed);

  function [2:0] op_of(input [3:0] c);
    op_of = (c == 0) ? STOP : (c == 1) ? START : (c == 2) ? WANT : READ;
  endfunction

  always @(posedge clk) begin
    sck_q <= sck; line_q <= line;
    if (!rst_n) begin
      op <= NONE; nr <= 4'd0; samples <= 8'd0; waiting <= 1'b0; pushed <= 1'b0; done <= 1'b0; since <= 3'd4;
      sck_q <= 1'b1; line_q <= 1'b1;
    end else begin
      nr <= edges;
      done <= done_now;
      waiting <= waiting_now;
      if (tick && scl_in && waiting_now) begin
        waiting <= 1'b0;
        if (op == WRITE || (op == READ && edges <= 8)) samples <= {samples[6:0], sda_in};
      end
      if (change) since <= {2'd0, tick};
      else if (tick && since != 7) since <= since + 3'd1;
      if (rx_push) pushed <= 1'b1;
      if (pop && op == WANT) begin op <= WRITE; data_q <= tx_data; nr <= 4'd0; end
      else if (pop) begin op <= op_of(tx_data[3:0]); cmd <= tx_data[3:0]; nr <= 4'd0; pushed <= 1'b0; done <= 1'b0; end
    end
  end

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  reg in_reset = 1'b1;              // the reset pins are on the outputs from the first clock edge in reset
  always @(posedge clk) in_reset <= !rst_n;

  wire idle_pins = !change && since_now >= 3;
  // the data byte bit that is on SDA after `8 - c0` shifts
  wire bit_out = data_q[c0[2:0]];
  wire [7:0] shifted = data_q << (4'd8 - c0);

  always @* if (!first && !in_reset) begin
    // ---- the spec ----
    if (rise) begin
      assert (line == line_q);
      case (op)
        STOP:    assert (nr == 0 && !line);
        START:   assert (nr == 0 && line);
        WRITE:   assert (nr < 9 && line == (nr < 8 ? data_q[3'd7 - nr[2:0]] : 1'b1));
        READ:    assert (nr < 9 && line == (nr < 8 ? 1'b1 : nack));
        default: assert (0);
      endcase
    end
    if (sda_edge) assert ((op == START && !line) || (op == STOP && line));
    if (change) assert (since >= (sck ? 3'd6 : 3'd4));             // a rising edge ends a low time
    if (rx_push) assert (((op == WRITE && edges == 9) || (op == READ && edges == 8)) && !pushed && rx_data == samples);
    if (pop && op != WANT) assert (finished);

`ifndef SPEC_ONLY
    // ---- what each state knows (what induction needs) ----
    assert (rx == samples);
    // the monitor is only waiting for SCL where the program is
    if (waiting_now) assert (state == BR || state == AKR || state == RR || state == CK || state == S2 || state == P2);
    case (state)
      INIT: assert (dwell == 0 && ((op == NONE || (op == STOP && done)) && sck && line && idle_pins));
      HELD: assert (dwell == 0 && (finished && op != NONE && op != STOP && idle_pins && (op == START ? sck && !line : !sck)));
      CMD:  assert (dwell == 0 && (op == op_of(cmd) && cmd == sh[3:0] && nr == 0 && !done && !pushed && idle_pins));
      D0:   assert (dwell == 0 && (op == op_of(cmd) && c1 == cmd && nr == 0 && !done && !pushed && idle_pins));
      D1:   assert (dwell == 0 && (op == op_of(cmd) && cmd >= 1 && c1 == cmd - 4'd1 && nr == 0 && !done && !pushed && idle_pins));
      D2:   assert (dwell == 0 && (op == op_of(cmd) && cmd >= 2 && c1 == cmd - 4'd2 && nr == 0 && !done && !pushed && idle_pins));

      P1:   assert (op == STOP && !sck && !line && edges == 0 && !done_now && since_now + dwell >= 5);
      P2:   assert (op == STOP && sck && !line && edges == 1 && !done_now);
      P3:   assert (op == STOP && sck && line && edges == 1 && done_now && !change && since_now + dwell >= 3);
      S1:   assert (op == START && !sck && line && edges == 0 && !done_now && since_now + dwell >= 5);
      S2:   assert (dwell == 0 && (op == START && sck && line && edges == 1 && !done_now));
      S3:   assert (op == START && sck && line && edges == 1 && !done_now && !change && since_now + dwell >= 3);
      S4:   assert (op == START && sck && !line && edges == 1 && done_now && idle_pins);

      WW:   assert (dwell == 0 && (op == WANT && cmd == 2 && nr == 0 && !pushed && idle_pins));
      WL:   assert (dwell == 0 && (op == WRITE && sh == data_q && c0 == 8 && nr == 0 && !pushed && idle_pins));
      B:    assert (op == WRITE && !sck && c0 <= 7 && edges == 4'd7 - c0 && sh == shifted && line == bit_out && !pushed
                    && since_now + dwell >= 5);
      BR:   assert (dwell == 0 && (op == WRITE && sck && c0 <= 7 && edges == 4'd8 - c0 && sh == shifted && line == bit_out && !pushed
                    && waiting_now));
      BH:   assert (op == WRITE && sck && c0 <= 7 && edges == 4'd8 - c0 && sh == shifted && line == bit_out && !pushed
                    && !waiting_now && !change && since_now + dwell >= 3);
      AK:   assert (op == WRITE && !sck && line && c0 == 0 && edges == 8 && !pushed && since_now + dwell >= 5);
      AKR:  assert (dwell == 0 && (op == WRITE && sck && line && edges == 9 && !pushed && waiting_now));
      AKS:  assert (op == WRITE && sck && line && edges == 9 && !pushed && !waiting_now && !change && since_now + dwell >= 3);
      PUSH: assert (dwell == 0 && (op == WRITE && sck && line && edges == 9 && pushed && idle_pins));
      END:  assert ((op == WRITE || op == READ) && !sck && line == (op == READ ? nack : 1'b1) && edges == 9 && pushed
                    && since_now + dwell >= 3);

      RD:   assert (dwell == 0 && (op == READ && cmd >= 3 && c1 == cmd - 4'd3 && c0 == 8 && nr == 0 && !pushed && idle_pins));
      RL:   assert (op == READ && cmd >= 3 && c1 == cmd - 4'd3 && !sck && line && c0 <= 7 && edges == 4'd7 - c0 && !pushed
                    && since_now + dwell >= 5);
      RR:   assert (dwell == 0 && (op == READ && cmd >= 3 && c1 == cmd - 4'd3 && sck && line && c0 <= 7 && edges == 4'd8 - c0 && !pushed
                    && waiting_now));
      RS:   assert (op == READ && cmd >= 3 && c1 == cmd - 4'd3 && sck && line && c0 <= 7 && edges == 4'd8 - c0 && !pushed
                    && !waiting_now && !change && since_now + dwell >= 3);
      RP:   assert (dwell == 0 && (op == READ && cmd >= 3 && c1 == cmd - 4'd3 && sck && line && edges == 8 && pushed && idle_pins));
      MA:   assert (op == READ && cmd == 3 && !sck && !line && edges == 8 && pushed && since_now + dwell >= 5);
      MN:   assert (op == READ && cmd > 3 && !sck && line && edges == 8 && pushed && since_now + dwell >= 5);
      CK:   assert (dwell == 0 && (op == READ && cmd >= 3 && sck && line == nack && edges == 9 && pushed));
      CKH:  assert (op == READ && cmd >= 3 && sck && line == nack && edges == 9 && pushed && !change && since_now + dwell >= 3);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants, fixed inputs so that the search is a simulation: a tick every clock, a command byte always offered
  // (`TXV, chosen per mutant), SDA high, and SCL high except with STRETCH, where it is stretched 30 clocks in every 32
  reg [4:0] cyc = 5'd0;
  always @(posedge clk) cyc <= cyc + 5'd1;
  always @* begin
`ifdef STRETCH
    assume (scl_in == (cyc >= 5'd30));
`else
    assume (scl_in);
`endif
    assume (tick && tx_valid && tx_data == `TXV && sda_in);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: a read that is NACKed reaches its result byte, with ticks every clock and the bus never stretched
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h04 && scl_in);
    if (!first) assume (rst_n);
    cover (rx_push && op == READ);
  end
`endif
endmodule
