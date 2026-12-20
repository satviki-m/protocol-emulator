// tick_gen: divides the chip clock to the engine's tick. One tick every `period` clocks (0 or 1: every clock).
// An engine's whole protocol timing is counted in ticks, so `period` sets its speed (baud rate, bus clock).
`default_nettype none
module tick_gen (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,         // 0 holds the counter at zero and gives no ticks
    input  wire [15:0] period,
    output wire        tick
);
  reg  [15:0] count;
  wire        last = (count + 16'd1 >= period);

  assign tick = run && last;

  always @(posedge clk)
    if (!rst_n || !run || last) count <= 16'd0;
    else                        count <= count + 16'd1;
endmodule
