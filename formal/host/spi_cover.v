// Cover: with a fixed, well-behaved host the SPI slave does complete a write and then return a register value, so the
// claims of spi_slave_proof.v are not vacuous. Every input is derived from a counter, which keeps the search instant.
`default_nettype none
module spi_cover (input wire clk);
  reg [8:0] t = 9'd0;
  always @(posedge clk) t <= t + 9'd1;
  wire rst_n = t >= 9'd4;
  // two accesses of 16 SCK pulses, levels of 3 clocks: from clock 8 (write 0xC3 to 0x2A) and from clock 128 (read 0x2A)
  wire       second = t >= 9'd128;
  wire [8:0] u = t - (second ? 9'd128 : 9'd8);
  wire       csn = !(t >= 9'd8 && u < 9'd99);
  wire [8:0] slot = u / 9'd6;
  wire       sck = !csn && slot < 9'd16 && (u % 9'd6) >= 9'd3;
  wire [15:0] word = second ? 16'h2A00 : 16'hAAC3;
  wire       mosi = slot < 9'd16 && word[4'd15 - slot[3:0]];

  wire miso, wr_pulse, rd_pulse;
  wire [6:0] addr;
  wire [7:0] wdata;
  // through the proof's harness, so that its host-timing assumptions and claims hold on this very trace
  spi_slave_proof chk (.clk(clk), .rst_n(rst_n), .sck(sck), .csn(csn), .mosi(mosi), .rdata(8'hA5),
                       .mon_miso(miso), .mon_wr(wr_pulse), .mon_rd(rd_pulse), .mon_addr(addr), .mon_wdata(wdata));

  reg       wrote = 1'b0, sck_q = 1'b0;
  reg [15:0] got = 16'd0;                               // what the host samples at its rising edges
  always @(posedge clk) begin
    sck_q <= sck;
    if (wr_pulse && addr == 7'h2A && wdata == 8'hC3) wrote <= 1'b1;
    if (second && sck && !sck_q) got <= {got[14:0], miso};
  end
  always @* cover (wrote && second && u == 9'd99 && got[7:0] == 8'hA5);
endmodule
