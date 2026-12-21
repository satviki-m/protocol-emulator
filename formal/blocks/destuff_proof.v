// Proof: the destuffer on an arbitrary (possibly illegal) wire stream.
//  A stuffing violation is exactly "LIMIT counted bits in a row, then one more that continues the run"
//  (CAN: LIMIT equal bits then another equal bit; USB: LIMIT ones then another one).
//  stuff_error must be raised on exactly those steps, and data_valid must be low exactly on a due stuff bit.
`default_nettype none
module destuff_proof #(parameter LIMIT = 5, parameter ONLY_ONES = 0) (
    input wire clk, input wire rst_n, input wire restart, input wire step, input wire wire_bit
);
  wire data_valid, data_out, stuff_error, last_bit;  wire [3:0] run_count;
  bit_destuffer rx (.limit(LIMIT), .only_ones(ONLY_ONES != 0), .clk(clk), .rst_n(rst_n), .restart(restart), .step(step),
      .wire_bit(wire_bit), .data_valid(data_valid), .data_out(data_out), .stuff_error(stuff_error),
      .run_count(run_count), .last_bit(last_bit));

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  // independent record of the run, updated after each step
  reg       m_last = 1'b0;
  reg [3:0] m_run  = 4'd0;
  always @(posedge clk) begin
    if (!rst_n || restart) begin m_last <= 1'b0; m_run <= 4'd0; end
    else if (step) begin
      m_last <= wire_bit;
      if (ONLY_ONES) m_run <= wire_bit ? m_run + 4'd1 : 4'd0;
      else           m_run <= (wire_bit == m_last && m_run != 0) ? m_run + 4'd1 : 4'd1;
    end
  end

  wire full      = (m_run >= LIMIT);
  wire violation = full && (ONLY_ONES ? wire_bit : (wire_bit == m_last));

  always @* if (!first) begin
    assert (stuff_error == (step && violation));
    assert (data_valid  == (step && !full));
    assert (run_count == m_run && last_bit == m_last);     // strengthening
  end
endmodule
