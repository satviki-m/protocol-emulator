// EXPERIMENT: same interface as src/table_mem.v, stored in level-sensitive latches (sg13g2 dlhq-style cell `latch`).
// The write enable of each word comes straight from a flip-flop, so it cannot glitch. `wdata` must be stable during the
// cycle after `we` (true in the chip: it is the host's staging register, which only changes on a later SPI write).
// `waddr` is sampled with `we`. The table is only written while the engine is in reset (host_regs enforces that).
`default_nettype none
module table_mem #(
    parameter NS = 16,
    parameter W  = 51,
    parameter AB = 4
) (
    input  wire            clk,
    input  wire            we,
    input  wire [AB-1:0]   waddr,
    input  wire [W-1:0]    wdata,
    output wire [NS*W-1:0] tbl
);
  reg [NS-1:0] gate;
  integer k;
  always @(posedge clk)
    for (k = 0; k < NS; k = k + 1) gate[k] <= we && (waddr == k[AB-1:0]);

  genvar i, b;
  generate
    for (i = 0; i < NS; i = i + 1) begin : w
      for (b = 0; b < W; b = b + 1) begin : c
        latch cell_i (.G(gate[i]), .D(wdata[b]), .Q(tbl[i*W+b]));
      end
    end
  endgenerate
endmodule
