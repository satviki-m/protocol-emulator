// Top of the cover runs: the arbitration harness with every input a constant (reset for one cycle, a tick every cycle,
// byte 0xA5 always offered). With free inputs the solver did not get past step 50 of the ~93 it needs.
`default_nettype none
module i2c_arb_cover #(parameter CMODE = 0) (input wire clk);
  reg started = 1'b0;
  always @(posedge clk) started <= 1'b1;
  i2c_arb_proof #(.CMODE(CMODE)) h (.clk(clk), .rst_n(started), .tick(1'b1), .tx_valid(1'b1), .tx_data(8'hA5), .slv_sda(1'b1));
endmodule
