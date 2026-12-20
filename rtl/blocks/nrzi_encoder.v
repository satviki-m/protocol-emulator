// nrzi_encoder: NRZI line code as used by USB. A 0 data bit toggles the line level, a 1 keeps it.
`default_nettype none
module nrzi_encoder (
    input  wire clk,
    input  wire rst_n,          // idle level is 1 (J state)
    input  wire step,           // one bit time
    input  wire data_in,
    output wire level,          // line level for this bit time
    output wire previous_level  // (for checking) level of the previous bit time
);
  reg previous;                 // level of the previous bit time
  assign previous_level = previous;
  assign level = data_in ? previous : ~previous;

  always @(posedge clk)
    if (!rst_n)     previous <= 1'b1;
    else if (step)  previous <= level;
endmodule
