// Progress check: can_tx_proof.v's assertions hold for a transmitter that never sends, so this drives one whole frame
// through the same harness and requires the result byte. CMODE 0: a receiver acknowledges (result 0); 1: nobody does
// (result 1); 2: another node wins arbitration (result 2). Every input comes from a counter or a constant.
`default_nettype none
module can_tx_cover #(parameter CMODE = 0) (input wire clk);
  `include "vector.vh"
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;

  wire       pop, push, line;
  wire [7:0] data;
  wire [4:0] state;
  wire       ack_slot = state == 5'd22 || state == 5'd23;              // ACK_S, ACK_M
  wire       bus = CMODE == 2 ? 1'b0 : (CMODE == 0 && ack_slot) ? 1'b0 : line;

  reg [3:0] i = 4'd0;                                                  // next byte of the host
  always @(posedge clk) if (started && pop && i != 4'd15) i <= i + 4'd1;
  wire [7:0] tx_data = HOST[8*i +: 8];

  can_tx_proof h (.clk(clk), .rst_n(started), .tick(1'b1), .tx_valid(i < HOST_N), .tx_data(tx_data), .miso(bus),
                  .mon_pop(pop), .mon_push(push), .mon_data(data), .mon_line(line), .mon_state(state));

  always @* if (started) cover (push && data == CMODE);
endmodule
