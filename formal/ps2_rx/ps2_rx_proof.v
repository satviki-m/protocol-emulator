// Program-level proof: the PS/2 receiver (programs/ps2_rx.sm) on the real engine RTL, for every tick pattern.
//
// Spec, in ticks of 10 us, on the wires as the ticks see them:
//   (a) while the device behaves (each clock level lasts at least 3 ticks, at most 5 inside a frame, DATA holds while
//       CLOCK is low, and DATA is 0 at the first falling edge of a frame): a frame is a start bit, 8 data bits, a parity bit and a stop bit, each taken at a falling edge of
//       CLOCK. It gives one result byte, the first data bit in bit 7, on the tick after the stop bit, exactly if the parity
//       is odd and the stop bit is 1. Nothing else is ever pushed.
//   (b) for ANY waveform: once CLOCK has been high for 22 ticks (220 us) the receiver is idle, so it cannot stay misaligned
`default_nettype none
`include "table.vh"
module ps2_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso,                // DATA
    input wire miso2                // CLOCK
);
  localparam IDLE = 0, START = 1, ARM = 2, HIGHE = 3, FALLE = 4, BITE = 5, NEXTE = 6, HIGHO = 7, FALLO = 8, BITO = 9,
             NEXTO = 10, PHIE = 11, PLOE = 12, PARE = 13, PHIO = 14, PLOO = 15, PARO = 16, PARM = 17, SHI = 18, SLO = 19,
             STOP = 20, PUSH = 21, END = 22,
             SKIP = 23, SKIPH = 24, SKIPL = 25;
  wire             rx_push;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(miso2),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .c1(c1), .rx_o(rx), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  reg       lvl = 1'b1;             // CLOCK on the last tick
  reg [2:0] cnt = 3'd7;             // ticks it has had that level (stops at 7)
  reg [3:0] since = 4'd15;          // ticks since the last falling edge (stops at 15)
  reg [3:0] n = 4'd0;               // falling edges of the frame in progress; 0 between frames
  reg       mf = 1'b1;              // DATA at the last falling edge
  reg       odd = 1'b0;             // the data bits so far have an odd number of ones
  reg       pok = 1'b0;             // the parity bit was right
  reg [7:0] byte_q = 8'd0;
  reg       due = 1'b0;             // a good stop bit was taken on the last tick
  reg       healthy = 1'b1;         // the device has behaved since the reset
  reg [4:0] hi = 5'd0;              // ticks of CLOCK high in a row (stops at 31)

  wire fall = tick && lvl && !miso2;
  wire bad = (tick && miso2 != lvl && cnt < 3'd3) || (tick && miso2 == lvl && n != 0 && cnt >= 3'd5)
             || (!lvl && !miso2 && miso != mf) || (fall && n == 0 && miso);      // a frame begins with a 0
  wire good_now = healthy && !bad;
  always @(posedge clk)
    if (!rst_n) begin
      lvl <= 1'b1; cnt <= 3'd7; since <= 4'd15; n <= 4'd0; mf <= 1'b1; odd <= 1'b0; pok <= 1'b0; byte_q <= 8'd0;
      due <= 1'b0; healthy <= 1'b1; hi <= 5'd0;
    end else begin
      healthy <= good_now;
      if (tick) begin
        lvl <= miso2;
        cnt <= miso2 != lvl ? 3'd1 : cnt != 3'd7 ? cnt + 3'd1 : cnt;
        since <= fall ? 4'd0 : since != 4'd15 ? since + 4'd1 : since;
        hi <= !miso2 ? 5'd0 : hi != 5'd31 ? hi + 5'd1 : hi;
        due <= 1'b0;
      end
      if (fall) begin
        mf <= miso;
        if (n == 0) begin if (!miso) begin n <= 4'd1; odd <= 1'b0; end end
        else if (n <= 8) begin byte_q <= {byte_q[6:0], miso}; odd <= odd ^ miso; n <= n + 4'd1; end
        else if (n == 9) begin pok <= odd ^ miso; n <= 4'd10; end
        else begin due <= pok && miso; n <= 4'd0; end
      end
    end

  wire [3:0] c0_want = 4'd9 - n;
  wire [3:0] c1_want = 4'd15 - (since - 4'd1);
  wire       waiting = since >= 2 && since <= 10 && c1 == c1_want;    // the clock-lost count since the last edge
  wire       in_data = n >= 1 && n <= 8 && c0 == c0_want && waiting;

  always @* if (!first) begin
    // the spec
    if (rst_n && good_now) assert (rx_push == (due && tick));
    if (rx_push && good_now) assert (rx_data == byte_q);
    if (hi >= 5'd22) assert (state == IDLE);
`ifndef SPEC_ONLY
    assert (dwell == 0);
    // (b): how long CLOCK can have been high in each state
    case (state)
      IDLE:                          assert (1);
      FALLE, FALLO, PLOE, PLOO, SLO, SKIPL: begin assert ({1'b0, hi} + {2'd0, c1} <= 6'd19); end
      START, BITE, BITO, PARE, PARO, STOP: begin assert (hi == 0); end
      ARM, NEXTE, NEXTO, PARM, PUSH, SKIP: begin assert (hi <= 1); end
      default:                       assert (hi <= 2);     // HIGHE, HIGHO, PHIE, PHIO, SHI, END, SKIPH
    endcase
    // (a): where in the frame each state is
    if (healthy) begin
      assert (rx == byte_q && cnt >= 1);
      if (!lvl) assert (since < 4'd6 ? {1'b0, cnt} == since + 4'd1 : cnt >= 3'd6);     // low since the falling edge
      if (n != 0) assert (cnt <= 5 && (lvl ? since >= cnt && since <= cnt + 4'd4 : since == cnt - 4'd1));
      if (due) assert (state == STOP && mf);
      case (state)
        IDLE:  assert (n == 0 && lvl);
        START: assert (!lvl && c0 == 8 && !mf && n == 1 && since == 0 && !odd);
        ARM:   assert (!lvl && n == 1 && since == 1 && c0 == 8 && !odd && c1 == 15);
        HIGHE: assert (!lvl && in_data && !odd);
        HIGHO: assert (!lvl && in_data && odd);
        FALLE: assert (lvl && in_data && !odd);
        FALLO: assert (lvl && in_data && odd);
        BITE:  assert (!lvl && since == 0 && n >= 2 && n <= 9 && c0 == c0_want && c1 == 15 && odd == mf && rx[0] == mf);
        BITO:  assert (!lvl && since == 0 && n >= 2 && n <= 9 && c0 == c0_want && c1 == 15 && odd == !mf && rx[0] == mf);
        NEXTE: assert (!lvl && since == 1 && n >= 2 && n <= 9 && c0 == c0_want && c1 == 15 && !odd);
        NEXTO: assert (!lvl && since == 1 && n >= 2 && n <= 9 && c0 == c0_want && c1 == 15 && odd);
        PHIE:  assert (!lvl && n == 9 && waiting && !odd);
        PHIO:  assert (!lvl && n == 9 && waiting && odd);
        PLOE:  assert (lvl && n == 9 && waiting && !odd);
        PLOO:  assert (lvl && n == 9 && waiting && odd);
        PARE:  assert (!lvl && since == 0 && n == 10 && pok == mf);
        PARO:  assert (!lvl && since == 0 && n == 10 && pok == !mf);
        PARM:  assert (!lvl && since == 1 && n == 10 && pok && c1 == 15);
        SHI:   assert (!lvl && n == 10 && pok && waiting);
        SLO:   assert (lvl && n == 10 && pok && waiting);
        STOP:  assert (!lvl && since == 0 && n == 0 && due == mf);
        PUSH:  assert (!lvl && since == 1 && n == 0);
        END:   assert (!lvl && n == 0);
        SKIP:  assert (!lvl && since == 1 && n == 10 && !pok && c1 == 15);
        SKIPH: assert (!lvl && n == 10 && !pok && waiting);
        SKIPL: assert (lvl && n == 10 && !pok && waiting);
        default: assert (0);
      endcase
    end
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants and the cover, a fixed input with a tick every clock and 4 ticks a clock level: 0x03 with a WRONG parity
  // bit, then 0x01 with the right one
  reg [7:0] cyc = 8'd0;             // 8 ticks a bit, 16 bit times a frame and its gap
  always @(posedge clk) cyc <= cyc + 8'd1;
  wire [3:0] bitno = cyc[6:3];
  wire [15:0] frame = cyc[7] ? 16'b11111_1_0_00000001_0 : 16'b11111_1_0_00000011_0;    // bit 0 first: start, data, parity, stop
  wire clock_w = bitno > 4'd10 || !cyc[2];
  always @* begin
    assume (tick && miso == frame[bitno] && miso2 == clock_w);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity, run together with SPEC_ONLY's fixed input: that frame is received
  always @* cover (rx_push && good_now);
`endif
endmodule
