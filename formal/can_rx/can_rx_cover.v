// Progress check: can_rx_proof.v's assertions hold for a receiver that never receives, so this sends one whole frame
// (from the reference model) through the same harness and requires the bytes and a good status. A tick every cycle.
`default_nettype none
module can_rx_cover (input wire clk);
  `include "vector.vh"
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;

  localparam [9:0] T0 = 10'd16;                                        // the bus is idle before this
  reg [9:0] t = 10'd0;
  always @(posedge clk) if (started) t <= t + 10'd1;
  wire [9:0] at = t - T0;
  wire       rxd = (t >= T0 && at[9:3] < WIRE_N) ? WIRE[at[9:3]] : 1'b1;

  wire       push;
  wire [7:0] data;
  can_rx_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .miso(rxd), .resync_en(1'b1),
                  .mon_push(push), .mon_data(data), .mon_state());

  reg [2:0] got = 3'd0;
  reg       right = 1'b1;                                              // the earlier bytes were the frame's
  always @(posedge clk) if (started && push) begin
    if (got != 3'd7) got <= got + 3'd1;
    if ((got == 3'd0 && data != 8'h12) || (got == 3'd1 && data != 8'h30) || (got == 3'd3 && data != 8'hA5)) right <= 1'b0;
  end
  // bytes delivered: two of header, the one with the DLC, one data byte, then the status (01: CRC good, no stuff error)
  always @* if (started) cover (push && got == 3'd4 && right && data == 8'h01);
endmodule
