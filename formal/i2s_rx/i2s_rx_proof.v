// Program-level proof: the I2S receiver (programs/i2s_rx.sm) on the real engine RTL, for any tick pattern and any data.
//
// Spec, in ticks: after two ticks of start-up it runs frames of 132 ticks forever. A frame is 32 bit cells of 4 ticks
// (BCK low for two, high for two) in four bytes, and after each byte one more tick with BCK high on which the byte is
// pushed: 0..31 left high, 32 push, 33..64 left low, 65 push, 66..97 right high, 98 push, 99..130 right low, 131 push.
// WS is 0 for the left word and 1 for the right, changing one bit cell before the word starts: 1 on ticks 61..126.
// SD is sampled as BCK rises; each pushed byte is the last 8 samples, the first of them in bit 7.
`default_nettype none
`include "table.vh"
module i2s_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso
);
  localparam IDLE = 0, START = 1, AL = 2, AH = 3, AP = 4, BL = 5, BH = 6, ZL = 7, ZH = 8, ZP = 9, CL = 10, CH = 11, CP = 12,
             DL = 13, DH = 14, YL = 15, YH = 16, YP = 17;
  wire             sck, cs, rx_push;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire [7:0]       rx, rx_data;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .sck(sck), .cs_n(cs), .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .rx_o(rx), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // ---------- monitor ----------
  reg [1:0] run = 2'd0;             // 0 after reset, 1 one tick later, 2 in the frames
  reg [7:0] ph = 8'd0;              // tick within the frame
  reg [7:0] samples = 8'd0;

  // the frame as four byte groups of 33 ticks
  wire [1:0] group = ph < 8'd33 ? 2'd0 : ph < 8'd66 ? 2'd1 : ph < 8'd99 ? 2'd2 : 2'd3;
  wire [7:0] base = group == 2'd0 ? 8'd0 : group == 2'd1 ? 8'd33 : group == 2'd2 ? 8'd66 : 8'd99;
  wire [7:0] at = ph - base;        // 0..32; 32 is the push tick
  wire       pushing = at == 8'd32;
  wire       rises = run == 2'd2 && tick && !pushing && at[1:0] == 2'd1;     // the next tick raises BCK
  always @(posedge clk)
    if (!rst_n) begin run <= 2'd0; ph <= 8'd0; samples <= 8'd0; end
    else if (tick) begin
      if (run != 2'd2) run <= run + 2'd1;
      else ph <= ph == 8'd131 ? 8'd0 : ph + 8'd1;
      if (rises) samples <= {samples[6:0], miso};
    end

  wire [3:0] cell_no = at[5:2];     // 0..7

  always @* if (!first) begin
    // the spec
    assert (sck == (run == 2'd2 && (pushing || at[1])));
    assert (cs == (run == 2'd2 && ph >= 8'd61 && ph <= 8'd126));
    if (rst_n) assert (rx_push == (run == 2'd2 && tick && at == 8'd31));
    if (rx_push) assert (rx_data == samples);
`ifndef SPEC_ONLY
    assert (rx == samples);
    assert (ph <= 8'd131 && run != 2'd3);
    if (run != 2'd2) assert (ph == 0 && state == (run == 2'd0 ? IDLE : START) && dwell == 0 && (run == 0 || c0 == 8));
    else case (state)
      // groups 0 and 2: 8 bits, c0 from 8. Groups 1 and 3: 7 bits (c0 from 7), then a cell of their own for the last one
      AL:      assert (group == 0 && at < 32 && at[1:0] == 2'd1 - dwell[1:0] && dwell <= 1 && c0 == 4'd8 - cell_no);
      AH:      assert (group == 0 && at < 32 && at[1:0] == 2'd3 - dwell[1:0] && dwell <= 1 && c0 == 4'd7 - cell_no);
      AP:      assert (group == 0 && pushing && c0 == 7 && dwell == 0);
      BL:      assert (group == 1 && at < 28 && at[1:0] == 2'd1 - dwell[1:0] && dwell <= 1 && c0 == 4'd7 - cell_no);
      BH:      assert (group == 1 && at < 28 && at[1:0] == 2'd3 - dwell[1:0] && dwell <= 1 && c0 == 4'd6 - cell_no);
      ZL:      assert (group == 1 && dwell <= 1 && at == 8'd29 - {3'd0, dwell} && c0 == 0);
      ZH:      assert (group == 1 && dwell <= 1 && at == 8'd31 - {3'd0, dwell} && c0 == 0);
      ZP:      assert (group == 1 && pushing && c0 == 8 && dwell == 0);
      CL:      assert (group == 2 && at < 32 && at[1:0] == 2'd1 - dwell[1:0] && dwell <= 1 && c0 == 4'd8 - cell_no);
      CH:      assert (group == 2 && at < 32 && at[1:0] == 2'd3 - dwell[1:0] && dwell <= 1 && c0 == 4'd7 - cell_no);
      CP:      assert (group == 2 && pushing && c0 == 7 && dwell == 0);
      DL:      assert (group == 3 && at < 28 && at[1:0] == 2'd1 - dwell[1:0] && dwell <= 1 && c0 == 4'd7 - cell_no);
      DH:      assert (group == 3 && at < 28 && at[1:0] == 2'd3 - dwell[1:0] && dwell <= 1 && c0 == 4'd6 - cell_no);
      YL:      assert (group == 3 && dwell <= 1 && at == 8'd29 - {3'd0, dwell} && c0 == 0);
      YH:      assert (group == 3 && dwell <= 1 && at == 8'd31 - {3'd0, dwell} && c0 == 0);
      YP:      assert (group == 3 && pushing && c0 == 8 && dwell == 0);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, SD changing every 5 clocks
  reg [3:0] cyc = 4'd0;
  always @(posedge clk) cyc <= cyc == 4'd9 ? 4'd0 : cyc + 4'd1;
  always @* begin
    assume (tick && miso == (cyc < 4'd5));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  // non-vacuity: the fourth byte of a frame
  always @* begin
    assume (tick);
    if (!first) assume (rst_n);
    cover (rx_push && group == 2'd3);
  end
`endif
endmodule
