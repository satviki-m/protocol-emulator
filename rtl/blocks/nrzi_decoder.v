// nrzi_decoder: undoes nrzi_encoder. No level change means 1, a change means 0.
`default_nettype none
module nrzi_decoder (
    input  wire clk,
    input  wire rst_n,
    input  wire step,           // one bit time; level is valid
    input  wire level,
    output wire data_out,
    output wire previous_level  // (for checking)
);
  reg previous;
  assign previous_level = previous;
  assign data_out = (level == previous);

  always @(posedge clk)
    if (!rst_n)     previous <= 1'b1;
    else if (step)  previous <= level;
endmodule
