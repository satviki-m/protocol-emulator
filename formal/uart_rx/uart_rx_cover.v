// Non-vacuity: the harness of uart_rx_proof.v driven by a scripted sender (a tick every cycle, 8 ticks per bit):
// 0xA3, then 0x5C with no gap, a glitch of one tick, a frame with a low stop bit, and 0x01. Checked: exactly the three
// good bytes arrive, bit-reversed, and the framing-error flag was raised and cleared again.
`default_nettype none
module uart_rx_cover (input wire clk);
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;

  localparam [39:0] FIRST = {1'b1, 8'h01, 1'b0, 1'b0, 8'h42, 1'b0, 1'b1, 8'h5C, 1'b0, 1'b1, 8'hA3, 1'b0};  // sent from bit 0
  // bits 0..9 = 0xA3, 10..19 = 0x5C, 20..29 = 0x42 with a low stop bit, 30..39 = 0x01
  reg [9:0] t = 10'd0;
  always @(posedge clk) if (started) t <= t + 10'd1;

  // time line in ticks: frames 0xA3 and 0x5C at 8..167, glitch at 184, bad frame at 200..279, 0x01 at 304..383
  wire [9:0] a = t - 10'd8, b = t - 10'd200, c = t - 10'd304;
  wire rxd = (t >= 10'd8 && t < 10'd168)   ? FIRST[a[9:3]] :
             (t == 10'd184)                ? 1'b0 :
             (t >= 10'd200 && t < 10'd280) ? FIRST[7'd20 + {1'b0, b[8:3]}] :
             (t >= 10'd304 && t < 10'd384) ? FIRST[7'd30 + {1'b0, c[8:3]}] : 1'b1;

  wire       push, line;
  wire [7:0] data;
  uart_rx_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .rxd(rxd), .rx_push_o(push), .rx_data_o(data), .line_o(line));

  reg [2:0] got = 3'd0;
  reg       flagged = 1'b0;
  always @(posedge clk) if (started) begin
    if (push && got != 3'd7) got <= got + 3'd1;
    if (!line) flagged <= 1'b1;
  end

  always @* if (started) begin
    if (push) begin
      assert (got < 3);
      if (got == 0) assert (data == 8'hC5);        // 0xA3 reversed
      if (got == 1) assert (data == 8'h3A);        // 0x5C reversed
      if (got == 2) assert (data == 8'h80);        // 0x01 reversed
    end
    cover (t == 10'd400 && got == 3 && flagged && line);
  end
endmodule
