// Program-level proof: the I2S transmitter (programs/i2s_tx.sm) on the real engine RTL, for every byte sequence, any
// host timing and any tick pattern.
//
// Spec, at the pins (`line` = SD, `sck` = BCK, `cs` = WS), for bit clocks numbered 0..31 in a frame:
//   * one byte is taken from the FIFO for every 8 bit clocks, and SD carries it MSB first
//   * WS is high for bit clocks 15 to 30 (it changes one bit before each 16-bit sample) and low otherwise
//   * SD and WS do not change while BCK is high
// (A byte "taken" while the FIFO is empty is whatever tx_data then holds: the underrun the program's header describes.)
`default_nettype none
`include "table.vh"
module i2s_tx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, START = 1, LL = 2, LH = 3, LZL = 4, LZH = 5, RL = 6, RH = 7, RZL = 8, RZH = 9;
  wire             pop, line, sck, cs;
  wire [7:0]       sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire [3:0]       s_cnt;           // the engine's count of bits left in its shift register (connected in run.sh)

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .sck(sck), .cs_n(cs), .state(state), .c0(c0), .sh_o(sh), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  reg in_reset = 1'b1;              // the reset pins are on the outputs from the first clock edge in reset
  always @(posedge clk) in_reset <= !rst_n;

  reg [5:0] nb = 6'd0;              // rising edges of BCK in this frame, 0..32
  reg [7:0] cur = 8'd0;             // the byte taken last
  reg       fresh = 1'b0;           // taken and no bit of it clocked yet
  reg       sck_q = 1'b0, cs_q = 1'b0, line_q = 1'b1;
  wire rise = sck && !sck_q;
  wire [5:0] at = nb == 6'd32 ? 6'd0 : nb;                       // the number of this bit clock
  wire [5:0] done = rise ? at + 6'd1 : nb;                        // including a rising edge that is visible now
  always @(posedge clk) begin
    sck_q <= sck; cs_q <= cs; line_q <= line;
    if (!rst_n) begin nb <= 6'd0; fresh <= 1'b0; sck_q <= 1'b0; cs_q <= 1'b0; end
    else begin
      nb <= done;
      if (rise) fresh <= 1'b0;
      if (pop) begin cur <= tx_data; fresh <= 1'b1; if (state == IDLE || state == START) nb <= 6'd0; end
    end
  end

  wire [3:0] k_low  = {1'b0, at[2:0]} + 4'd1;                    // bits of `cur` put on SD, in the states with BCK low
  wire [3:0] k_high = {1'b0, done[2:0] - 3'd1} + 4'd1;           // and with BCK high
  wire [7:0] sh_low = cur << k_low, sh_high = cur << k_high;
  wire       sd_low = cur[3'd7 - at[2:0]];

  always @* if (!first && !in_reset) begin
    // the spec
    if (rise) assert (line == cur[3'd7 - at[2:0]] && cs == (at >= 15 && at < 31) && fresh == (at[2:0] == 0));
    if (sck && sck_q) assert (line == line_q && cs == cs_q);
    // (the next byte may be taken in the clock in which the last rising edge shows)
    if (pop) assert ((!fresh || rise) && (done[2:0] == 0 || state == IDLE));
`ifndef SPEC_ONLY
    assert (dwell == 0 && nb <= 32);
    if (sck && !rise) assert (!fresh);
    case (state)
      IDLE:  assert (!sck && !cs && !fresh && !rise);
      START: assert (!sck && !cs && !rise && nb == 0 && fresh && sh == cur && s_cnt == 8 && c0 == 15);
      LL:    assert (!sck && !cs && !rise && at <= 14 && c0 == 4'd15 - at[3:0] && line == sd_low && sh == sh_low
                     && s_cnt == 4'd8 - k_low && fresh == (at[2:0] == 0));
      LH:    assert (sck && !cs && done >= 1 && done <= 15 && c0 == 4'd15 - done[3:0] && sh == sh_high && s_cnt == 4'd8 - k_high);
      LZL:   assert (!sck && cs && !rise && nb == 15 && line == cur[0] && sh == 0 && s_cnt == 0 && !fresh);
      LZH:   assert (sck && cs && done == 16 && c0 == 15 && s_cnt == 0 && sh == 0);
      RL:    assert (!sck && cs && !rise && nb >= 16 && nb <= 30 && c0 == 4'd15 - nb[3:0] && line == sd_low && sh == sh_low
                     && s_cnt == 4'd8 - k_low && fresh == (at[2:0] == 0));
      RH:    assert (sck && cs && done >= 17 && done <= 31 && c0 == 4'd15 - done[3:0] && sh == sh_high && s_cnt == 4'd8 - k_high);
      RZL:   assert (!sck && !cs && !rise && nb == 31 && line == cur[0] && sh == 0 && s_cnt == 0 && !fresh);
      RZH:   assert (sck && !cs && done == 32 && c0 == 15 && s_cnt == 0 && sh == 0);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock and a byte always offered
  always @* begin
    assume (tick && tx_valid && tx_data == 8'hA6);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  reg again = 1'b0;
  always @(posedge clk) if (nb == 32) again <= 1'b1;
  always @* begin
    assume (tick && tx_valid);
    if (!first) assume (rst_n);
    cover (again && rise);
  end
`endif
endmodule
