// stuff_tracker: remembers how long the current run of identical bits is, and says when a stuff bit is due.
//
// Bit stuffing keeps a long run of equal bits from appearing on the wire, so the receiver can keep its clock locked.
//   CAN : after `limit` (5) equal bits of either value, a bit of the opposite value is inserted.
//   USB : after `limit` (6) ones, a zero is inserted (zeros are not counted).
// A stuff bit is itself a bit on the wire, so it is counted like any other (for CAN it starts the next run).
//
// Used by both bit_stuffer (transmit) and bit_destuffer (receive): they feed it the bit that is on the wire.
`default_nettype none
module stuff_tracker (
    input  wire clk,
    input  wire rst_n,
    input  wire [3:0] limit,    // run length that makes a stuff bit due (CAN 5, USB 6); change only between frames,
                                // and it takes one clock to be seen
    input  wire only_ones,      // 0: count runs of either value (CAN)   1: count only runs of ones (USB)
    input  wire restart,        // start of a new frame: forget the history
    input  wire step,           // one bit time has passed; wire_bit is valid
    input  wire wire_bit,       // the bit on the wire during this step (data bit or stuff bit)
    output wire stuff_due,      // the NEXT bit on the wire must be a stuff bit
    output wire stuff_bit,      // ...and this is its value
    output wire [3:0] run_count,   // (for checking) current run length
    output wire last_bit           // (for checking) previous bit on the wire
);
  reg       last;             // the previous bit on the wire
  reg [3:0] run;              // how many bits in a row have been counted (see above)
  reg       due;              // run has reached the limit

  assign run_count = run;
  assign last_bit  = last;
  assign stuff_due = due;
  assign stuff_bit = only_ones ? 1'b0 : ~last;

  // CAN counts bits equal to the previous one; USB counts ones.
  wire       grows = only_ones ? wire_bit : (wire_bit == last);
  wire [3:0] longer  = run + 4'd1;
  wire [3:0] fresh   = only_ones ? 4'd0 : 4'd1;         // the run after a bit that ends it

  // `due` is run >= limit, in a flip-flop: the limit is compared with each value run can take, ahead of the clock edge, so
  // the signals that arrive late (step, the bit) only pick one. Comparing after the edge was too long a path for one
  // clock (60 MHz) in front of the engine's next-state logic.

  always @(posedge clk) begin
    if (!rst_n || restart) begin
      last <= 1'b0;
      run  <= 4'd0;
      due  <= (limit == 4'd0);
    end else if (step) begin
      last <= wire_bit;
      run  <= grows ? longer : fresh;
      due  <= grows ? (longer >= limit) : (fresh >= limit);
    end else
      due  <= (run >= limit);
  end
`ifdef FORMAL
  reg       f_past = 1'b0;
  reg [3:0] f_limit;
  always @(posedge clk) begin f_past <= 1'b1; f_limit <= limit; end
  always @(posedge clk) if (f_past && limit == f_limit) assert (due == (run >= limit));
`endif
endmodule
