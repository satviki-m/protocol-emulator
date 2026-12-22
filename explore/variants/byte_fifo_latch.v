// EXPERIMENT: src/byte_fifo.v with latch storage. A pushed byte is held in `held` for one cycle while the word's gate
// (a flip-flop, so glitch-free) is open. Flags and pointers are as in the original; a pop of the byte pushed in the
// previous cycle is fine because the latch is already transparent then. (Keeps the original's `full` expression fix
// noted by the verification session: compare `level`.)
`default_nettype none
module byte_fifo #(
    parameter DEPTH_BITS = 3
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       clear,
    input  wire       push,
    input  wire [7:0] din,
    input  wire       pop,
    output wire [7:0] dout,
    output wire       empty,
    output wire       full,
    output wire [DEPTH_BITS:0] level,
    output reg        overflow
);
  localparam DEPTH = 1 << DEPTH_BITS;
  wire [7:0]          mem [0:DEPTH-1];
  reg [DEPTH_BITS:0] wr, rd;
  reg [7:0]          held;
  reg [DEPTH-1:0]    gate;
  wire do_push = rst_n && !clear && push && !full;

  assign level = wr - rd;
  assign empty = (wr == rd);
  assign full  = level == DEPTH[DEPTH_BITS:0];
  assign dout  = mem[rd[DEPTH_BITS-1:0]];

  integer k;
  always @(posedge clk) begin
    if (do_push) held <= din;
    for (k = 0; k < DEPTH; k = k + 1) gate[k] <= do_push && (wr[DEPTH_BITS-1:0] == k[DEPTH_BITS-1:0]);
    if (!rst_n || clear) begin
      wr <= 0; rd <= 0; overflow <= 1'b0;
    end else begin
      if (push && full) overflow <= 1'b1;
      if (push && !full) wr <= wr + 1'b1;
      if (pop && !empty) rd <= rd + 1'b1;
    end
  end

  genvar i, b;
  generate
    for (i = 0; i < DEPTH; i = i + 1) begin : w
      for (b = 0; b < 8; b = b + 1) begin : c
        latch cell_i (.G(gate[i]), .D(held[b]), .Q(mem[i][b]));
      end
    end
  endgenerate
endmodule
