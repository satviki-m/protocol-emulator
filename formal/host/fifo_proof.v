// Proof: byte_fifo is a queue. Reference: a shift register that drops its oldest entry on a pop (no pointers), driven
// by any push / pop / clear / reset sequence. Checked: level, empty, full, the oldest byte, and the sticky overflow.
`default_nettype none
`ifndef BITS
`define BITS 3                       // 8 bytes; the script also proves 4: 16 bytes, the receive queue
`endif
module fifo_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       clear,
    input wire       push,
    input wire [7:0] din,
    input wire       pop
);
  wire [7:0] dout;
  wire       empty, full, overflow;
  localparam B = `BITS, D = 1 << B;
  wire [B:0] level;
  byte_fifo #(.DEPTH_BITS(B)) dut (.clk(clk), .rst_n(rst_n), .clear(clear), .push(push), .din(din), .pop(pop),
                 .dout(dout), .empty(empty), .full(full), .level(level), .overflow(overflow));
  (* keep *) wire [B:0] probe_rd;                       // connected in the script: induction needs the storage
  (* keep *) wire [7:0] probe_m0, probe_m1, probe_m2, probe_m3, probe_m4, probe_m5, probe_m6, probe_m7,
                         probe_m8, probe_m9, probe_m10, probe_m11, probe_m12, probe_m13, probe_m14, probe_m15;
  wire [127:0] mem = {probe_m15, probe_m14, probe_m13, probe_m12, probe_m11, probe_m10, probe_m9, probe_m8,
                      probe_m7, probe_m6, probe_m5, probe_m4, probe_m3, probe_m2, probe_m1, probe_m0};

  reg [8*D-1:0] q = 0;             // the queued bytes, oldest at the bottom
  reg [B:0]  n = 0;
  reg        lost = 1'b0;
  wire take = pop && n != 0;
  wire put  = push && n != D;    // a push into a full queue is lost, even with a pop in the same cycle
  wire [B:0] at = n - {{B{1'b0}}, take};
  wire [8*D-1:0] shifted = take ? q >> 8 : q;
  always @(posedge clk)
    if (!rst_n || clear) begin n <= 0; lost <= 1'b0; q <= 0; end
    else begin
      if (push && n == D) lost <= 1'b1;
      q <= put ? (shifted & ~({{8*D-8{1'b0}}, 8'hFF} << {at, 3'd0})) | ({{8*D-8{1'b0}}, din} << {at, 3'd0}) : shifted;
      n <= at + {{B{1'b0}}, put};
    end

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);
  integer i;
  always @* if (!first) begin
    assert (n <= D);
    assert (level == n);
    assert (empty == (n == 0));
    assert (full == (n == D));
    assert (overflow == lost);
    if (n != 0) assert (dout == q[7:0]);
    for (i = 0; i < D; i = i + 1)                       // the storage holds the queue
      if (i < n) assert (mem[8 * ((probe_rd + i) & (D - 1)) +: 8] == q[8*i +: 8]);
  end
  always @* if (!first) cover (full && overflow);
endmodule
