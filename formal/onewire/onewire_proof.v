// Program-level proof: the 1-Wire master (programs/onewire_master.sm) on the real engine RTL, for every command and data
// byte, any host timing, any tick pattern and any behaviour of the bus.
//
// Spec, in ticks of 6 us (`line` 1 = released):
//   * command byte, low 4 bits: 0 reset, 1 exchange a byte (the next byte), 2..15 one time slot (bit 0 of the next byte)
//   * a time slot: low for 1 tick, then the data bit until 10 ticks, then released for 2 ticks. The bus is sampled 2 ticks
//     after the slot starts. A byte is 8 slots, LSB first; the result byte holds the samples, the first in bit 7
//   * reset: low for exactly 80 ticks (480 us), then released; presence is the bus LOW 12 ticks (72 us) after release;
//     the result is given no sooner than 93 ticks after release and nothing is driven meanwhile. It is 1 only if presence
//     was seen AND the bus is high again at the end of that window (a bus stuck low gives 0)
//   * a command is finished before the next one is taken, and then the next one is taken at once
`default_nettype none
`include "table.vh"
module onewire_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
  localparam INIT = 0, CMD = 1, D0 = 2, D1 = 3, BY = 4, BT = 5, WAIT = 6, LOAD = 7, LOW = 8, DATA = 9, SMP = 10, REL = 11,
             PUSH = 12, R0 = 13, RL = 14, RP = 15, RS = 16, RT = 17, RQ = 18, ONE = 19, CODE = 20;
  wire             pop, line, rx_push;
  wire [7:0]       rx_data, rx, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .c1(c1), .rx_o(rx), .sh_o(sh),
      .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  reg in_reset = 1'b1;
  always @(posedge clk) in_reset <= !rst_n;

  localparam NONE = 3'd0, WANT = 3'd1, SLOT = 3'd2, RESET = 3'd3;
  reg [2:0] mode = NONE;
  reg [3:0] cmd = 4'd0;
  reg [7:0] k = 8'd0;               // ticks since the byte was taken (WANT: stops at 4)
  reg [3:0] p = 4'd0;               // tick within the slot: 0 before the first one, then 1..12
  reg [2:0] i = 3'd0;               // slot number
  reg [7:0] data_q = 8'd0, samples = 8'd0;
  reg       absent = 1'b0;          // the presence sample: 1 = nobody pulled the bus low
  reg       settled = 1'b1;         // a tick has passed since the last command finished
  wire [2:0] last = cmd == 4'd1 ? 3'd7 : 3'd0;
  wire       byte_done = tick && mode == SLOT && p == 4'd12 && i == last;
  wire       reset_done = tick && mode == RESET && ((k == 8'd176 && (absent || !miso)) || k == 8'd177);
  always @(posedge clk)
    if (!rst_n) begin mode <= NONE; cmd <= 4'd0; k <= 8'd0; p <= 4'd0; i <= 3'd0; samples <= 8'd0; absent <= 1'b0; settled <= 1'b1; end
    else if (pop && mode == NONE) begin cmd <= tx_data[3:0]; k <= 8'd0; mode <= tx_data[3:0] == 4'd0 ? RESET : WANT; end
    else if (pop) begin mode <= SLOT; data_q <= tx_data; p <= 4'd0; i <= 3'd0; end
    else if (tick) begin
      settled <= 1'b1;
      case (mode)
        WANT:  if (k != 8'd4) k <= k + 8'd1;
        SLOT: begin
          if (p == 4'd2) samples <= {samples[6:0], miso};                         // the tick that ends DATA
          if (p != 4'd12) p <= p + 4'd1;
          else if (i != last) begin p <= 4'd1; i <= i + 3'd1; end
          else begin mode <= NONE; settled <= 1'b0; end
        end
        RESET: begin
          k <= k + 8'd1;
          if (k == 8'd94) begin absent <= miso; samples <= {samples[6:0], miso}; end
          if (reset_done) begin mode <= NONE; settled <= 1'b0; end
        end
        default: ;
      endcase
    end

  wire want_line = mode == SLOT ? (p == 4'd1 ? 1'b0 : (p >= 4'd2 && p <= 4'd10) ? data_q[i] : 1'b1)
                 : mode == RESET ? !(k >= 8'd3 && k <= 8'd82) : 1'b1;

  always @* if (!first && !in_reset) begin
    // the spec
    assert (line == want_line);
    if (pop) assert (rst_n && tick && tx_valid && (mode == NONE || (mode == WANT && k == 4)));
    if (rst_n && tick && tx_valid && ((mode == NONE && settled) || (mode == WANT && k == 4))) assert (pop);
    if (rst_n) assert (rx_push == (byte_done || reset_done));
    if (rx_push && byte_done) assert (cmd == 4'd1 ? rx_data == samples : rx_data[0] == samples[0]);
    if (rx_push && reset_done) assert (rx_data == {7'd0, k == 8'd177});        // 177: present, and the bus came back high
`ifndef SPEC_ONLY
    assert (rx == samples);
    if (mode == NONE && !settled) assert (state == PUSH || state == CODE);
    case (state)
      INIT:  assert (mode == NONE && dwell == 0 && settled);
      CMD:   assert ((mode == RESET ? cmd == 0 : mode == WANT && cmd != 0) && k == 0 && sh[3:0] == cmd && dwell == 0);
      D0:    assert ((mode == RESET ? cmd == 0 : mode == WANT && cmd != 0) && k == 1 && c1 == cmd && dwell == 0);
      D1:    assert (mode == WANT && cmd >= 1 && k == 2 && c1 == cmd - 4'd1 && dwell == 0);
      BY:    assert (mode == WANT && cmd == 1 && k == 3 && c0 == 8 && dwell == 0);
      BT:    assert (mode == WANT && cmd >= 2 && k == 3 && c0 == 1 && dwell == 0);
      WAIT:  assert (mode == WANT && cmd >= 1 && k == 4 && c0 == (cmd == 1 ? 4'd8 : 4'd1) && dwell == 0);
      LOAD:  assert (mode == SLOT && cmd >= 1 && p == 0 && i == 0 && sh == data_q && c0 == (cmd == 1 ? 4'd8 : 4'd1) && dwell == 0);
      LOW:   assert (mode == SLOT && cmd >= 1 && p == 1 && i <= last && sh == (data_q >> i) && c0 == {1'b0, last} + 4'd1 - {1'b0, i}
                     && dwell == 0);
      DATA:  assert (mode == SLOT && cmd >= 1 && p == 2 && i <= last && sh == (data_q >> ({1'b0, i} + 4'd1))
                     && c0 == {1'b0, last} - {1'b0, i} && dwell == 0);
      SMP:   assert (mode == SLOT && cmd >= 1 && dwell <= 7 && p == 4'd10 - dwell[3:0] && i <= last
                     && sh == (data_q >> ({1'b0, i} + 4'd1)) && c0 == {1'b0, last} - {1'b0, i});
      REL:   assert (mode == SLOT && cmd >= 1 && dwell <= 1 && p == 4'd12 - dwell[3:0] && i <= last
                     && sh == (data_q >> ({1'b0, i} + 4'd1)) && c0 == {1'b0, last} - {1'b0, i});
      PUSH:  assert (mode == NONE && !settled && dwell == 0);
      R0:    assert (mode == RESET && k == 2 && c0 == 5 && dwell == 0);
      RL:    assert (mode == RESET && dwell <= 15 && c0 <= 4 && k == 8'd3 + (8'd4 - {4'd0, c0}) * 8'd16 + 8'd15 - {3'd0, dwell});
      RP:    assert (mode == RESET && dwell <= 11 && c0 == 0 && k == 8'd94 - {3'd0, dwell});
      RS:    assert (mode == RESET && k == 95 && c0 == 5 && dwell == 0 && rx[0] == absent);
      RT:    assert (mode == RESET && dwell <= 15 && c0 <= 4 && rx[0] == absent
                     && k == 8'd96 + (8'd4 - {4'd0, c0}) * 8'd16 + 8'd15 - {3'd0, dwell});
      RQ:    assert (mode == RESET && k == 176 && c0 == 0 && dwell == 0 && rx[0] == absent);
      ONE:   assert (mode == RESET && k == 177 && c0 == 1 && dwell == 0 && !absent);
      CODE:  assert (mode == NONE && !settled && dwell == 0);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, one command byte repeated (`TXV), a bus that changes every 7 clocks
  reg [3:0] cyc = 4'd0;
  always @(posedge clk) cyc <= cyc == 4'd13 ? 4'd0 : cyc + 4'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == `TXV && miso == (cyc < 4'd7));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h02);
    if (!first) assume (rst_n);
    cover (rx_push);
  end
`endif
endmodule
