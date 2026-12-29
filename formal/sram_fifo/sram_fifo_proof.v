// Proof: sram_fifo is a queue of 2048 bytes. Any bytes, pushes, pops, clears and resets, at any time.
//   - it counts right: full exactly when 2048 bytes are inside, and never both a read and a write of the memory;
//   - one byte, chosen freely among all that are ever pushed, is followed: when the ones ahead of it have gone, it is
//     the one shown. The byte is arbitrary, so nothing is lost, repeated, changed or overtaken.
// With SPACED also: a queue that holds something never says it is empty, if pushes are at least 4 clocks apart (the host
// needs 96) and pops at least 2. Without that limit the bytes still come out right, but may be late.
// The memory is replaced by the one address where the followed byte is kept; every other address reads as anything.
`default_nettype none
module sram_fifo_proof (
    input wire        clk,
    input wire        rst_n,
    input wire        clear,
    input wire        push,
    input wire [7:0]  din,
    input wire        pop,
    input wire        choose,                // follow the byte pushed now
    input wire [7:0]  anything
);
  wire [7:0]  dout, mem_wdata;
  wire        empty, full, mem_write, mem_read;
  wire [10:0] mem_addr;
  reg  [7:0]  mem_rdata;
  sram_fifo dut (.clk(clk), .rst_n(rst_n), .clear(clear), .push(push), .din(din), .pop(pop), .dout(dout), .empty(empty), .full(full),
                 .mem_write(mem_write), .mem_read(mem_read), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata));
  // connected in the script: induction needs to see inside
  (* keep *) wire [11:0] p_wr, p_rd, p_fetch;
  (* keep *) wire        p_arriving;
  (* keep *) wire [3:0]  p_front_wr, p_front_rd;
  (* keep *) wire [7:0]  p_m0, p_m1, p_m2, p_m3, p_m4, p_m5, p_m6, p_m7;
  wire [63:0] front = {p_m7, p_m6, p_m5, p_m4, p_m3, p_m2, p_m1, p_m0};

  // reference: how many bytes went in and out since the queue was last emptied
  reg  [11:0] in = 0, out = 0;
  wire [11:0] count = in - out;
  wire        take = pop && !empty;
  wire        put  = push && count != 12'd2048;
  always @(posedge clk)
    if (!rst_n || clear) begin in <= 0; out <= 0; end
    else begin in <= in + {11'd0, put}; out <= out + {11'd0, take}; end

  // the followed byte: its number, its value, and its place in the memory
  reg         following = 1'b0;
  reg  [11:0] number;
  reg  [7:0]  value, stored;
  wire        start = choose && put && !following;
  wire [10:0] place = start ? in[10:0] : number[10:0];
  always @(posedge clk) begin
    if (start) begin number <= in; value <= din; end
    if (!rst_n || clear) following <= 1'b0;
    else if (start) following <= 1'b1;
    else if (take && out == number) following <= 1'b0;
    if (mem_write && mem_addr == place) stored <= mem_wdata;
    if (mem_read) mem_rdata <= (mem_addr == place) ? stored : anything;
  end

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  wire [11:0] ahead   = number - out;        // bytes that leave before the followed one
  wire [11:0] fetched = p_fetch - out;       // bytes in the front queue or on their way to it
  always @* if (!first) begin
    assert (count <= 12'd2048);
    assert (full == (count == 12'd2048));
    assert (!(mem_write && mem_read));
    assert (count != 0 || empty);
    if (mem_read) assert (p_fetch - out < count);                       // only bytes that are there are read
    if (following && ahead == 0 && !empty) assert (dout == value);
    // how the parts hang together
    assert (p_wr == in && p_rd == out);
    assert (fetched <= 12'd8 && fetched <= count);
    assert (!p_arriving || fetched != 0);
    assert (p_front_rd == out[3:0]);
    assert (p_front_wr == p_fetch[3:0] - {3'd0, p_arriving});
    if (following) begin
      assert (ahead < count);
      if (ahead >= fetched) assert (stored == value);                   // still waiting in the memory
      else if (p_arriving && ahead == fetched - 12'd1) assert (mem_rdata == value);
      else assert (front[8 * number[2:0] +: 8] == value);
    end
  end

`ifdef SPACED
  reg [2:0] since_push = 3'd7;
  reg       popped = 1'b0;
  always @(posedge clk) begin
    since_push <= push ? 3'd0 : (since_push == 3'd7 ? 3'd7 : since_push + 3'd1);
    popped <= pop;
  end
  always @* begin
    if (push) assume (since_push >= 3'd3);
    if (pop) assume (!popped);
  end
  always @* if (!first) begin
    assert (empty == (count == 0));
    if (count > 12'd5) assert (fetched >= 12'd5);                       // the front queue is kept filled
    else assert (fetched + 12'd1 >= count);
  end
`endif

  always @* if (!first) begin
    cover (following && ahead == 0 && take && number == 12'd12);        // a byte that came through the memory leaves
    cover (following && ahead == 12'd9 && p_arriving);
  end
endmodule
