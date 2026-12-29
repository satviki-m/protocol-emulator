// sram_fifo: a byte queue as deep as an SRAM, with the same interface and timing as byte_fifo.
// Every byte is written to the SRAM. In front of it sits a byte_fifo of 8, which is what the engine reads from:
//   - a byte that finds nothing waiting in the SRAM and room in the front queue goes to both at once, so a short
//     message behaves exactly as it would without the SRAM;
//   - otherwise it waits in the SRAM and is copied to the front queue as soon as there is room.
// `keep` marks a place: the bytes taken from there on stay in the SRAM, and `rewind` goes back to the mark (the front
// queue is filled again, which takes 3 clocks). In state 0 of the engine (`idle`) nothing is kept.
// The SRAM does one thing per clock and a write comes first. The front queue hides this as long as the host's pushes are
// a few clocks apart (one takes at least 96) and the engine does not take a byte in every clock for hundreds of clocks.
`default_nettype none
module sram_fifo #(
    parameter AW = 11                        // depth = 2^AW bytes
) (
    input  wire          clk,
    input  wire          rst_n,
    input  wire          clear,              // throw everything away
    input  wire          push,
    input  wire [7:0]    din,
    input  wire          pop,
    input  wire          keep,
    input  wire          rewind,
    input  wire          idle,
    output wire [7:0]    dout,               // the oldest byte (valid when !empty)
    output wire          empty,
    output wire          full,               // a push is dropped
    // the memory: a byte read in one clock is on mem_rdata in the next
    output wire          mem_write,
    output wire          mem_read,
    output wire [AW-1:0] mem_addr,
    output wire [7:0]    mem_wdata,
    input  wire [7:0]    mem_rdata
);
  // Positions in the SRAM; one extra bit tells "full" from "empty".
  reg [AW:0] wr;                             // the next byte pushed goes here
  reg [AW:0] fetch;                          // the next byte to copy to the front queue
  reg [AW:0] rd;                             // the next byte the engine takes
  reg [AW:0] mark;                           // the oldest byte still needed: that of `keep`, else the same as rd
  reg        kept;                           // `mark` stays behind
  reg        arriving;                       // mem_rdata holds a byte for the front queue

  wire          taken   = pop && !empty;
  wire [AW:0]   rd_next = taken ? rd + 1'b1 : rd;
  wire [AW:0]   used    = wr - mark;
  assign full = used[AW];

  wire       store   = push && !full && !clear && rst_n;
  wire       waiting = fetch != wr;
  wire [3:0] front_level;
  wire       room    = front_level + {3'd0, arriving} < 4'd8;
  wire       direct  = store && !waiting && !arriving && room;
  wire       copy    = !store && waiting && room && !clear && rst_n;

  assign mem_write = store;
  assign mem_read  = copy;
  assign mem_addr  = store ? wr[AW-1:0] : fetch[AW-1:0];
  assign mem_wdata = din;

  always @(posedge clk) begin
    if (!rst_n || clear) begin
      wr       <= 0;
      fetch    <= 0;
      rd       <= 0;
      mark     <= 0;
      kept     <= 1'b0;
      arriving <= 1'b0;
    end else begin
      if (store) wr <= wr + 1'b1;
      if (rewind) begin
        rd       <= mark;
        fetch    <= mark;
        arriving <= 1'b0;
        kept     <= 1'b0;
      end else begin
        rd       <= rd_next;
        if (direct || copy) fetch <= fetch + 1'b1;
        arriving <= copy;
        if (keep) begin                      // the byte taken in this clock is the first one kept
          mark <= rd;
          kept <= 1'b1;
        end else if (idle || !kept) begin
          mark <= rd_next;
          kept <= 1'b0;
        end
      end
    end
  end

  /* verilator lint_off PINCONNECTEMPTY */
  byte_fifo front (.clk(clk), .rst_n(rst_n), .clear(clear || rewind), .push(direct || arriving), .din(arriving ? mem_rdata : din),
                   .pop(pop), .dout(dout), .empty(empty), .full(), .level(front_level), .overflow());
  /* verilator lint_on PINCONNECTEMPTY */
endmodule
