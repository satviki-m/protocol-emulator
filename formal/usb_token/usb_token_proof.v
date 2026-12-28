// Check: USB low-speed token transmitter (programs/usb_ls_token_tx.sm) on the real engine RTL + tx_pipeline.
// The expected line level for every bit time comes from sw/model/usb_token.py (written from the USB rules, not from
// the RTL or the program). The host offers the 4 bytes in order; every cycle is a tick.
// Checked, for the given token: every bit time is exactly 8 ticks apart, the level after bit n equals the model's
// level n (SYNC, PID, data, CRC5, stuff bits, NRZI), nothing extra is sent, and the line is back to idle (J) at the end.
// This is a test on concrete vectors (bounded model check), not a proof for all tokens. run.sh picks tokens that put a
// stuff bit in every place one can fall. Every input is a constant, so the solver only has to run the design.
`default_nettype none
`include "table.vh"
`include "vector.vh"
module usb_token_proof (input wire clk);
  reg first = 1'b1;  always @(posedge clk) first <= 1'b0;
  wire rst_n = !first;                          // one cycle of reset

  reg [2:0] npop = 3'd0;
  wire [7:0] tx_data = HOST_BYTES[31 - 8*npop -: 8];
  wire pop, bit_sent, rx_push, line, sck, cs_n;
  wire [7:0] rx_data, sh_o, rx_o;
  wire [ABITS-1:0] state;  wire [3:0] c0;  wire [4:0] dw;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(1'b1), .tbl(TABLE), .stuff_en(1'b1), .nrzi_en(1'b1), .resync_en(1'b0), .stuff_limit(4'd6), .stuff_only_ones(1'b1), .crc_width(5'd5), .crc_poly(16'h0005), .crc_init(16'h001F), .crc_residue(16'h000C), .crc_invert(1'b1), .tx_valid(npop < 3'd4), .tx_data(tx_data), .miso(1'b1), .miso2(1'b1),
      .pop(pop), .bit_sent(bit_sent), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n),
      .state(state), .c0(c0), .dwell_o(dw), .sh_o(sh_o), .rx_o(rx_o));

  reg [7:0] n = 8'd0;          // bit times sent so far
  reg [7:0] g = 8'd0;          // cycles since the last one
  reg [9:0] cyc = 10'd0;
  always @(posedge clk) if (rst_n) begin
    cyc <= cyc + 10'd1;
    if (pop) npop <= npop + 3'd1;
    if (bit_sent) begin n <= n + 8'd1; g <= 8'd0; end else if (g != 8'hFF) g <= g + 8'd1;
  end

  always @* if (!first && rst_n) begin
    if (bit_sent) assert (n < NBITS);                          // nothing extra is sent
    if (bit_sent && n != 0) assert (g == 8'd7);                // bit times are 8 ticks apart
    if (n != 0 && !(n == NBITS && g >= 8'd8)) assert (line == EXPECT[n - 1]);   // the level held until the next bit time (or the idle return after the last)
    if (npop > 4) assert (0);                                  // a token needs exactly 4 host bytes
    if (cyc == 10'd300) begin
      assert (n == NBITS);                                     // the whole frame was sent
      assert (line == 1'b1 && state == 0);                     // and the line is back to idle
    end
  end
  always @* if (!first) cover (n == NBITS);
endmodule
