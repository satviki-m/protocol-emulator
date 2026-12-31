// Proof: queue_sram (two bytes in each 16-bit word of the IHP SRAM block) is a memory of 2048 bytes, as the proof of
// sram_fifo takes it to be (formal/sram_fifo):
//   - a byte written to an address and read later comes back on `rdata` in the clock after the read, whatever was
//     written to the other byte of the same word, or anywhere else, in between;
//   - `rdata` stays the same until the next read.
// One address, chosen freely, is followed, so this holds for every address.
// Assumed: never a read and a write in one clock (sram_fifo proves `!(mem_write && mem_read)`).
// The SRAM block is described in sram_block.v from the operation table of its data sheet.
`default_nettype none
module queue_sram_proof (
    input wire        clk,
    input wire        write,
    input wire        read,
    input wire [10:0] addr,
    input wire [7:0]  wdata
);
  wire [7:0] rdata;
  queue_sram dut (.clk(clk), .write(write), .read(read), .addr(addr), .wdata(wdata), .rdata(rdata));

  (* anyconst *) wire [10:0] chosen;        // the followed byte; the script makes the SRAM description keep its word
  (* keep *) wire [15:0] p_word;             // connected in the script: that word's contents
  wire which = chosen[0];                    // the upper or the lower byte of it

  always @* assume (!(write && read));

  // the followed byte: was it written since the start, and with what
  reg       written = 1'b0;
  reg [7:0] value;
  always @(posedge clk)
    if (write && addr == chosen) begin written <= 1'b1; value <= wdata; end

  // what rdata must show after a read of the followed byte
  reg       read_any = 1'b0;                 // a read has happened
  reg       read_it  = 1'b0;                 // the last read was of the followed byte, after it was written
  reg [7:0] expect;
  always @(posedge clk)
    if (read) begin
      read_any <= 1'b1;
      read_it  <= written && addr == chosen;
      expect   <= value;
    end

  reg       first = 1'b1;
  reg [7:0] rdata_q;
  reg       read_q = 1'b0;
  always @(posedge clk) begin first <= 1'b0; rdata_q <= rdata; read_q <= read; end

  always @* if (!first) begin
    if (read_it) assert (rdata == expect);
    if (read_any && !read_q) assert (rdata == rdata_q);                // held until the next read
    if (written) assert ((which ? p_word[15:8] : p_word[7:0]) == value);   // (for induction)
  end

  always @* if (!first) begin
    cover (read_it && which && rdata == 8'hA5 && p_word[7:0] == 8'h3C);    // upper byte, the lower one different
    cover (read_it && !which && rdata == 8'h5A && p_word[15:8] == 8'hC3);  // lower byte, the upper one different
  end
endmodule
