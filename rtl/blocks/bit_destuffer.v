// bit_destuffer (receive side): removes stuff bits from an incoming bit stream.
//
// Each `step` is one received bit. If a stuff bit was due it is dropped (`data_valid` = 0) and checked:
// a wrong value raises `stuff_error` (a violation of the stuffing rule: on CAN this is an error frame).
`default_nettype none
module bit_destuffer #(
    parameter LIMIT     = 5,
    parameter ONLY_ONES = 0
) (
    input  wire clk,
    input  wire rst_n,
    input  wire restart,
    input  wire step,
    input  wire wire_bit,       // bit received from the wire
    output wire data_valid,     // wire_bit is a data bit (not a stuff bit)
    output wire data_out,
    output wire stuff_error,    // a stuff bit was due and the received bit was not the required value
    output wire [3:0] run_count,   // (for checking) tracker state
    output wire last_bit
);
  wire stuff_due, stuff_bit;

  assign data_valid   = step && !stuff_due;
  assign data_out     = wire_bit;
  assign stuff_error  = step && stuff_due && (wire_bit != stuff_bit);

  stuff_tracker #(.LIMIT(LIMIT), .ONLY_ONES(ONLY_ONES)) tracker (
      .clk(clk), .rst_n(rst_n), .restart(restart), .step(step),
      .wire_bit(wire_bit), .stuff_due(stuff_due), .stuff_bit(stuff_bit),
      .run_count(run_count), .last_bit(last_bit));
endmodule
