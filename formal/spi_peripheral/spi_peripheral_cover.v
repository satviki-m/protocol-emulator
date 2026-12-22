// Non-vacuity: the harness of spi_peripheral_proof.v driven by a scripted controller and host (a tick every cycle, the
// shortest half period the header allows, 4 ticks). Reply 0x3C is queued before the first byte and nothing after it, so
// the two bytes read back must be 0x3C and 0x00, and the host must get 0xA5 and 0x96.
`default_nettype none
module spi_peripheral_cover (input wire clk);
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;
  reg [9:0] t = 10'd0;
  always @(posedge clk) if (started) t <= t + 10'd1;

  localparam [15:0] OUT = 16'hA596;                     // the controller's bytes, sent from bit 15
  localparam T0 = 10'd16;                               // first byte starts; each bit is 4 ticks low, 4 ticks high
  wire [9:0] k = t - T0;
  wire busy = t >= T0 && k < 10'd128;
  wire sck  = busy && k[2];
  wire mosi = busy ? OUT[4'd15 - k[6:3]] : 1'b0;

  reg queued = 1'b1;
  wire pop, push, miso;
  wire [7:0] data;
  spi_peripheral_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .mosi(mosi), .sck(sck), .tx_valid(queued),
                          .tx_data(8'h3C), .pop_o(pop), .rx_push_o(push), .rx_data_o(data), .miso_o(miso));

  reg        sck_q = 1'b0;
  reg [15:0] back = 16'd0;                              // MISO at the rising edges
  reg [1:0]  n = 2'd0;
  always @(posedge clk) if (started) begin
    sck_q <= sck;
    if (pop) queued <= 1'b0;
    if (sck && !sck_q) back <= {back[14:0], miso};
    if (push && n != 2'd3) n <= n + 2'd1;
  end

  always @* if (started) begin
    if (push) begin
      assert (n < 2);
      if (n == 0) assert (data == 8'hA5);
      if (n == 1) assert (data == 8'h96);
    end
    if (t == T0 + 10'd140) assert (n == 2 && back == 16'h3C00);
    cover (t == T0 + 10'd140 && n == 2);
  end
endmodule
