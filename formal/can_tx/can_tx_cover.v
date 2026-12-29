// Progress check: can_tx_proof.v's assertions hold for a transmitter that never sends, so this drives whole frames
// through the same harness and requires the result byte. Every input comes from a counter or a constant. CMODE
//   0: a receiver acknowledges (result 0);
//   1: the bus is held dominant for 100 clocks first, and nobody acknowledges (result 1);
//   2: another node wins arbitration (result 2), and the frame goes through the second time (result 0).
`default_nettype none
module can_tx_cover #(parameter CMODE = 0) (input wire clk);
  `include "vector.vh"
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;

  wire       pop, rewind, push, line;
  wire [7:0] data;
  wire [4:0] state;
  wire       ack_slot = state == 5'd24 || state == 5'd25;              // ACK_S, ACK_M
  reg        lost = 1'b0;                                              // CMODE 2: the other node had its turn
  always @(posedge clk) if (started && push && data == 8'd2) lost <= 1'b1;
  wire       other = CMODE == 2 && !lost && state > 5'd4 && state < 5'd29;           // it is sending: PULL < state < R2
  reg  [6:0] clocks = 7'd0;
  always @(posedge clk) if (clocks != 7'd100) clocks <= clocks + 7'd1;
  wire       held = CMODE == 1 && clocks != 7'd100;
  wire       bus = (other || held || (CMODE != 1 && ack_slot)) ? 1'b0 : line;

  reg [3:0] i = 4'd0;                                                  // next byte of the host
  always @(posedge clk) if (started && rewind) i <= 4'd0; else if (started && pop && i != 4'd15) i <= i + 4'd1;
  wire [7:0] tx_data = HOST[8*i +: 8];

  can_tx_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .tx_valid(i < HOST_N), .tx_data(tx_data), .miso(bus),
                  .mon_pop(pop), .mon_rewind(rewind), .mon_push(push), .mon_data(data), .mon_line(line), .mon_state(state));

  always @* if (started) cover (push && (CMODE == 2 ? lost && data == 8'd0 : data == CMODE));
endmodule
