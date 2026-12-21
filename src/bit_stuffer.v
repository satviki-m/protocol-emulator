// bit_stuffer (transmit side): puts stuff bits into an outgoing bit stream.
//
// Each `step` is one bit time on the wire. If a stuff bit is due, it is sent instead of the data bit and
// `data_taken` is 0: the caller must hold the same data bit for the next step. Otherwise the data bit is sent
// and `data_taken` is 1: the caller moves on to the next data bit.
`default_nettype none
module bit_stuffer (
    input  wire clk,
    input  wire rst_n,
    input  wire [3:0] limit,    // stuffing rule, see stuff_tracker
    input  wire only_ones,
    input  wire restart,
    input  wire step,
    input  wire data_in,        // next data bit to send
    output wire wire_bit,       // bit to put on the wire this step
    output wire data_taken,     // 1: data_in was sent   0: a stuff bit was sent instead
    output wire [3:0] run_count,   // (for checking) tracker state
    output wire last_bit
);
  wire stuff_due, stuff_bit;

  assign wire_bit   = stuff_due ? stuff_bit : data_in;
  assign data_taken = !stuff_due;

  stuff_tracker tracker (
      .limit(limit), .only_ones(only_ones),
      .clk(clk), .rst_n(rst_n), .restart(restart), .step(step),
      .wire_bit(wire_bit), .stuff_due(stuff_due), .stuff_bit(stuff_bit),
      .run_count(run_count), .last_bit(last_bit));
endmodule
