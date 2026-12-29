// queue_sram: 2048 bytes of memory for the transmit queue of engine 0, made of one IHP SRAM block (1024 words of 16 bits).
// One access per clock; a byte read in one clock is on `rdata` in the next, and stays there until the next read.
`default_nettype none
module queue_sram (
    input  wire        clk,
    input  wire        write,
    input  wire        read,
    input  wire [10:0] addr,
    input  wire [7:0]  wdata,
    output wire [7:0]  rdata
);
  wire [15:0] word;
  reg         high;                          // the byte read is the upper half of its word
  always @(posedge clk) if (read) high <= addr[0];
  assign rdata = high ? word[15:8] : word[7:0];

  // src/config.json places the block and connects its power by this name: queue_memory.sram
  RM_IHPSG13_1P_1024x16_c2_bm_bist sram (
      .A_CLK(clk), .A_MEN(write || read), .A_WEN(write), .A_REN(read), .A_ADDR(addr[10:1]),
      .A_DIN({wdata, wdata}), .A_BM(addr[0] ? 16'hFF00 : 16'h00FF), .A_DOUT(word),
      .A_DLY(1'b1),                          // the data sheet wants this high
      .A_BIST_CLK(1'b0), .A_BIST_EN(1'b0), .A_BIST_MEN(1'b0), .A_BIST_WEN(1'b0), .A_BIST_REN(1'b0),
      .A_BIST_ADDR(10'd0), .A_BIST_DIN(16'd0), .A_BIST_BM(16'd0));
endmodule
