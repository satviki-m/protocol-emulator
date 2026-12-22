// Proof (bounded): with capture.sm loaded, every byte pushed holds 8 input values taken exactly 2 clocks apart, and
// consecutive bytes continue the same 2-clock grid (tick every clock). Any input waveform.
`default_nettype none
module capture_proof (input wire clk, input wire miso);
`include "capture_table.vh"
  reg rst_n = 0;
  always @(posedge clk) rst_n <= 1;
  wire rx_push; wire [7:0] rx_data; wire [ABITS-1:0] state;
  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(1'b1), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .resync_en(1'b0), .crc_width(5'd5),
      .crc_poly(16'd5), .crc_init(16'd0), .crc_residue(16'd0), .crc_invert(1'b0), .rx_push(rx_push), .rx_data(rx_data),
      .state(state), .pop(), .bit_sent(), .line(), .sck(), .cs_n(), .c0(), .c1(), .dwell_o(), .sh_o(), .rx_o(),
      .rx_state_o(), .tx_state_o());
  reg [31:0] hist = 0;                    // hist[k] = miso k+1 clocks ago
  reg [5:0]  since = 0;                   // clocks since the previous push (saturating)
  reg        pushed_before = 0;
  always @(posedge clk) begin
    hist <= {hist[30:0], miso};
    since <= rx_push ? 6'd1 : (since == 6'd63 ? since : since + 6'd1);
    if (rx_push) pushed_before <= 1;
  end
  // The word is read on entering PUSH (rx_push is in the cycle that enters it). The 8 samples were taken on the edges
  // that entered S1..S8: 15, 13, ..., 1 clocks before this cycle's edge.
  integer i;
  always @(posedge clk) if (rst_n && rx_push) begin
    for (i = 0; i < 8; i = i + 1) assert (rx_data[i] == hist[2*i]);
    if (pushed_before) assert (since == 6'd16);
  end
`ifdef COVER
  always @(posedge clk) cover (rx_push && pushed_before && rx_data == 8'hA5);
`endif
endmodule
