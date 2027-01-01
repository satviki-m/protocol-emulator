// byte_fifo: a small first-in first-out queue of bytes (8 deep by default).
// When full, a push is dropped and sets `overflow`, also in a clock that pops.
// `dout` always shows the oldest byte (valid when !empty). `push` while full (the byte is lost, and `overflow` is set) and `pop` while empty are ignored.
`default_nettype none
module byte_fifo #(
    parameter DEPTH_BITS = 3                 // depth = 2^DEPTH_BITS bytes
) (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       clear,                 // throw everything away
    input  wire       push,
    input  wire [7:0] din,
    input  wire       pop,
    output wire [7:0] dout,
    output reg        empty,
    output wire       full,
    output wire [DEPTH_BITS:0] level,      // how many bytes are waiting
    output reg        overflow               // a push was lost because the queue was full (sticky until `clear` or reset)
);
  localparam DEPTH = 1 << DEPTH_BITS;
  reg [7:0]          mem [0:DEPTH-1];
  reg [DEPTH_BITS:0] wr, rd;                 // one extra bit tells "full" from "empty"

  assign level = wr - rd;
  assign full  = level == DEPTH;                  // not (wr - rd): that widens to 32 bits and goes negative
  assign dout  = mem[rd[DEPTH_BITS-1:0]];

  // without `clear`, which comes late: an empty queue forgets what is written here
  always @(posedge clk)
    if (push && !full) mem[wr[DEPTH_BITS-1:0]] <= din;

  always @(posedge clk) begin
    if (!rst_n || clear) begin
      wr <= 0;
      rd <= 0;
      empty <= 1'b1;
      overflow <= 1'b0;
    end else begin
      if (push && full) overflow <= 1'b1;
      if (push && !full) wr <= wr + 1'b1;
      if (pop && !empty) rd <= rd + 1'b1;
      if (push && !full)                                empty <= 1'b0;
      else if (pop && level == {{DEPTH_BITS{1'b0}}, 1'b1}) empty <= 1'b1;      // the last one is taken
    end
  end
endmodule
