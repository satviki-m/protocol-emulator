// Proof: sram_fifo is a queue of 2048 bytes. Any bytes, pushes, pops, clears and resets, at any time.
//   - it counts right: full exactly when 2048 bytes are inside (the kept ones too), and never both a read and a write of the memory;
//   - one byte, chosen freely among all that are ever pushed, is followed: when the ones ahead of it have gone, it is
//     the one shown. The byte is arbitrary, so nothing is lost, repeated, changed or overtaken;
//   - `rewind` goes back to the byte that was next at the last `keep`, and the bytes since then come again, the same.
// With SPACED also: a queue that holds something never says it is empty, if pushes are at least 4 clocks apart (the host
// needs 96) and pops at least 2. Without that limit the bytes still come out right, but may be late. After a `rewind` this
// holds once the front queue is full again (or has everything); until then a byte moves in every clock.
// The memory is replaced by the one address where the followed byte is kept; every other address reads as anything.
`default_nettype none
module sram_fifo_proof #(
    parameter AW = 11                        // the chip has 11; the script also tries a broken copy with a small one
) (
    input wire        clk,
    input wire        rst_n,
    input wire        clear,
    input wire        push,
    input wire [7:0]  din,
    input wire        pop,
    input wire        keep,
    input wire        rewind,
    input wire        idle,
    input wire        choose,                // follow the byte pushed now
    input wire [7:0]  anything
);
  wire [7:0]  dout, mem_wdata;
  wire        empty, full, mem_write, mem_read;
  wire [AW-1:0] mem_addr;
  reg  [7:0]  mem_rdata;
  localparam [AW:0] FULL = 1 << AW;
  sram_fifo #(.AW(AW)) dut (.clk(clk), .rst_n(rst_n), .clear(clear), .push(push), .din(din), .pop(pop), .keep(keep), .rewind(rewind), .idle(idle), .dout(dout), .empty(empty), .full(full),
                 .mem_write(mem_write), .mem_read(mem_read), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata));
  // connected in the script: induction needs to see inside
  (* keep *) wire [AW:0] p_wr, p_rd, p_fetch, p_mark;
  (* keep *) wire        p_arriving, p_kept, p_front_empty;
  (* keep *) wire [3:0]  p_front_wr, p_front_rd;
  (* keep *) wire [7:0]  p_m0, p_m1, p_m2, p_m3, p_m4, p_m5, p_m6, p_m7;
  wire [63:0] front = {p_m7, p_m6, p_m5, p_m4, p_m3, p_m2, p_m1, p_m0};

  // reference: how many bytes went in and out since the queue was last emptied
  reg  [AW:0] in = 0, out = 0, from = 0;     // `from`: where a rewind goes back to
  reg         held = 1'b0;                   // it stays behind `out`
  wire [AW:0] count = in - out;
  wire        take = pop && !empty;
  wire        put  = push && in - from != FULL;
  wire [AW:0] out_next  = rewind ? from : out + take;
  wire        held_next = !rewind && (keep || (held && !idle));
  wire [AW:0] from_next = rewind ? from : keep ? out : held_next ? from : out_next;
  always @(posedge clk)
    if (!rst_n || clear) begin in <= 0; out <= 0; from <= 0; held <= 1'b0; end
    else begin in <= in + put; out <= out_next; from <= from_next; held <= held_next; end

  // the followed byte: its number, its value, and its place in the memory
  reg         following = 1'b0;
  reg  [AW:0] number;
  wire [AW:0] behind = number - from;        // bytes kept before it; it is gone for good when `from` passes it
  reg  [7:0]  value, stored;
  wire        start = choose && put && !following;
  wire [AW-1:0] place = start ? in[AW-1:0] : number[AW-1:0];
  always @(posedge clk) begin
    if (start) begin number <= in; value <= din; end
    if (!rst_n || clear) following <= 1'b0;
    else if (start) following <= 1'b1;
    else if (from_next - from > behind) following <= 1'b0;
    if (mem_write && mem_addr == place) stored <= mem_wdata;
    if (mem_read) mem_rdata <= (mem_addr == place) ? stored : anything;
  end

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  wire        taken   = behind < out - from; // it has been taken, and may come again
  wire [AW:0] ahead   = number - out;        // bytes that leave before the followed one
  wire [2:0]  slot    = p_front_rd[2:0] + ahead[2:0];
  wire [AW:0] fetched = p_fetch - out;       // bytes in the front queue or on their way to it
  always @* if (!first) begin
    assert (count <= FULL);
    assert (in - from <= FULL && out - from <= in - from);
    assert (full == (in - from == FULL));
    assert (!(mem_write && mem_read));
    assert (count != 0 || empty);
    if (mem_read) assert (p_fetch - out < count);                       // only bytes that are there are read
    if (following && !taken && ahead == 0 && !empty) assert (dout == value);
    // how the parts hang together
    assert (p_wr == in && p_rd == out && p_mark == from && p_kept == held && (held || from == out));
    assert (fetched <= 12'd8 && fetched <= count);
    assert (!p_arriving || fetched != 0);
    assert (p_front_empty == (p_front_wr == p_front_rd));
    assert (p_front_wr - p_front_rd == fetched[3:0] - {3'd0, p_arriving});
    if (following) begin
      assert (behind < in - from);
      assert (stored == value);                                         // the memory has it as long as it may be needed
      if (!taken && ahead < fetched) begin
        if (p_arriving && ahead == fetched - 12'd1) assert (mem_rdata == value);
        else assert (front[8 * slot +: 8] == value);
      end
    end
  end

`ifdef SPACED
  reg [2:0] since_push = 3'd7;
  reg       popped = 1'b0;
  reg       refilling = 1'b0;                                           // after a rewind
  always @(posedge clk) begin
    if (rewind && rst_n && !clear) refilling <= 1'b1;
    else if (!rst_n || clear || ((fetched >= 12'd8 || fetched >= count) && (!p_arriving || fetched >= 12'd2))) refilling <= 1'b0;
    since_push <= push ? 3'd0 : (since_push == 3'd7 ? 3'd7 : since_push + 3'd1);
    popped <= pop;
  end
  always @* begin
    if (push) assume (since_push >= 3'd3);
    if (pop) assume (!popped);
  end
  always @* if (!first && refilling) begin
    if (rst_n && !clear && !rewind && fetched < count && fetched < 12'd8) assert (mem_read || mem_write);
  end
  always @* if (!first && !refilling) begin
    assert (empty == (count == 0));
    if (count > 12'd5) assert (fetched >= 12'd5);                       // the front queue is kept filled
    else assert (fetched + 12'd1 >= count);
  end
`endif

  always @* if (!first) begin
    cover (following && ahead == 0 && take && number == 12'd12);        // a byte that came through the memory leaves
    cover (following && taken && rewind && number == 12'd3);           // a byte that was taken comes back ...
    cover (following && !taken && ahead == 0 && take && p_front_rd != out[3:0]);      // ... and leaves again
    cover (following && ahead == 12'd9 && p_arriving);
  end
endmodule
