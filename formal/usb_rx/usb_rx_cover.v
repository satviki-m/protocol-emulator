// Non-vacuity: the harness of usb_rx_proof.v driven with one whole token from the Python model (sw/model/usb_token.py,
// written from the USB rules), then SE0 and idle. Every input is a constant or follows a counter. Checked: exactly five
// bytes arrive, they are the token's SYNC, PID and fields, and the status says no stuff error and CRC ok.
`default_nettype none
`include "vector.vh"
module usb_rx_cover (input wire clk);
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;

  reg [9:0] cyc = 10'd0;                        // cycles since reset; a bit time is 8 ticks, and every cycle is a tick
  always @(posedge clk) if (started) cyc <= cyc + 10'd1;

  localparam LEAD = 16, END = LEAD + 8 * NBITS;
  wire [9:0] k     = cyc - LEAD;
  wire       token = cyc >= LEAD && cyc < END;
  wire       se0   = cyc >= END && cyc < END + 16;
  wire       minus = token ? EXPECT[k[9:3]] : !se0;
  wire       plus  = token ? !EXPECT[k[9:3]] : 1'b0;

  wire       push;
  wire [7:0] byte_in;
  usb_rx_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .miso(minus), .miso2(plus), .resync_en(1'b1),
                  .rx_push_o(push), .rx_data_o(byte_in));

  reg [2:0] got = 3'd0;
  always @(posedge clk) if (started && push && got != 3'd7) got <= got + 3'd1;

  always @* if (started) begin
    if (push) begin
      assert (cyc < END + 32);
      if (got == 0) assert (byte_in == HOST_BYTES[31:24]);
      if (got == 1) assert (byte_in == HOST_BYTES[23:16]);
      if (got == 2) assert (byte_in == HOST_BYTES[15:8]);
      if (got == 3) assert (byte_in[7:5] == HOST_BYTES[7:5]);      // the other 5 bits are the CRC
      if (got == 4) assert (byte_in == 8'h01);
      assert (got < 5);
    end
    cover (got == 5 && cyc == END + 32);
  end
endmodule
