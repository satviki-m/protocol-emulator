// Proof: byte_fifo is a queue. Reference: a shift register that drops its oldest entry on a pop (no pointers), driven
// by any push / pop / clear / reset sequence. Checked: level, empty, full, the oldest byte, and the sticky overflow.
`default_nettype none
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
  wire [3:0] level;
  byte_fifo dut (.clk(clk), .rst_n(rst_n), .clear(clear), .push(push), .din(din), .pop(pop),
                 .dout(dout), .empty(empty), .full(full), .level(level), .overflow(overflow));
  (* keep *) wire [3:0] probe_rd;                       // connected in the script: induction needs the storage
  (* keep *) wire [7:0] probe_m0, probe_m1, probe_m2, probe_m3, probe_m4, probe_m5, probe_m6, probe_m7;
  wire [63:0] mem = {probe_m7, probe_m6, probe_m5, probe_m4, probe_m3, probe_m2, probe_m1, probe_m0};

  reg [63:0] q = 64'd0;             // the queued bytes, oldest at the bottom
  reg [3:0]  n = 4'd0;
  reg        lost = 1'b0;
  wire take = pop && n != 0;
  wire put  = push && n != 4'd8;    // a push into a full queue is lost, even with a pop in the same cycle
  wire [3:0] at = n - {3'd0, take};
  wire [63:0] shifted = take ? q >> 8 : q;
  always @(posedge clk)
    if (!rst_n || clear) begin n <= 4'd0; lost <= 1'b0; q <= 64'd0; end
    else begin
      if (push && n == 4'd8) lost <= 1'b1;
      q <= put ? (shifted & ~(64'hFF << {at, 3'd0})) | ({56'd0, din} << {at, 3'd0}) : shifted;
      n <= at + {3'd0, put};
    end

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);
  integer i;
  always @* if (!first) begin
    assert (n <= 4'd8);
    assert (level == n);
    assert (empty == (n == 0));
    assert (full == (n == 8));
    assert (overflow == lost);
    if (n != 0) assert (dout == q[7:0]);
    for (i = 0; i < 8; i = i + 1)                       // the storage holds the queue
      if (i < n) assert (mem[8 * ((probe_rd + i) & 4'd7) +: 8] == q[8*i +: 8]);
  end
  always @* if (!first) cover (full && overflow);
endmodule
