// tick_gen: divides the chip clock to the engine's tick. One tick every `period` clocks (0 or 1: every clock).
// An engine's whole protocol timing is counted in ticks, so `period` sets its speed (baud rate, bus clock).
// With `half` every second tick takes one clock more: half a clock per tick on average, so that 8 ticks can be 60 clocks.
`default_nettype none
module tick_gen (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        run,         // 0 holds the counter at zero and gives no ticks
    input  wire [15:0] period,
    input  wire        half,
    output wire        tick
);
  reg  [15:0] count;
  reg         longer;               // this tick is one with an extra clock
  wire        last = longer ? count >= period : count + 16'd1 >= period;

  assign tick = run && last;

  always @(posedge clk) begin
    if (!rst_n || !run || last) count <= 16'd0;
    else                        count <= count + 16'd1;
    if (!rst_n || !run) longer <= 1'b0;
    else if (last)      longer <= half && !longer;
  end
endmodule
