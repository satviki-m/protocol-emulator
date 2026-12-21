// Proof: bit stuffing. For every data stream and every step pattern:
//  (1) the wire never carries more than LIMIT equal counted bits in a row (monitor written from the rule, not the RTL);
//  (2) tx -> rx round trip: the destuffer drops exactly the stuff bits, returns exactly the data bits, never errors.
`default_nettype none
module stuff_proof #(parameter LIMIT = 5, parameter ONLY_ONES = 0) (
    input wire clk, input wire rst_n, input wire restart, input wire step, input wire data_in
);
  wire wire_bit, data_taken;
  wire [3:0] tx_run, rx_run;  wire tx_last, rx_last;
  bit_stuffer tx (.limit(LIMIT), .only_ones(ONLY_ONES != 0), .clk(clk), .rst_n(rst_n), .restart(restart), .step(step),
      .data_in(data_in), .wire_bit(wire_bit), .data_taken(data_taken), .run_count(tx_run), .last_bit(tx_last));

  wire data_valid, data_out, stuff_error;
  bit_destuffer rx (.limit(LIMIT), .only_ones(ONLY_ONES != 0), .clk(clk), .rst_n(rst_n), .restart(restart), .step(step),
      .wire_bit(wire_bit), .data_valid(data_valid), .data_out(data_out), .stuff_error(stuff_error), .run_count(rx_run), .last_bit(rx_last));

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  // --- independent monitor of the wire: length of the current run of equal bits ---
  reg       m_last = 1'b0;
  reg [3:0] m_run  = 4'd0;           // consecutive bits equal to m_last (ones only when ONLY_ONES)
  always @(posedge clk) begin
    if (!rst_n || restart) begin m_last <= 1'b0; m_run <= 4'd0; end
    else if (step) begin
      m_last <= wire_bit;
      if (ONLY_ONES) m_run <= wire_bit ? m_run + 4'd1 : 4'd0;
      else           m_run <= (wire_bit == m_last && m_run != 0) ? m_run + 4'd1 : 4'd1;
    end
  end

  always @* if (!first) begin
    // (1) after any step, the run on the wire is at most LIMIT
    assert (m_run <= LIMIT);
    // (2) round trip
    assert (!stuff_error);
    assert (data_valid == (step && data_taken));
    if (data_valid) assert (data_out == data_in);
    // strengthening: the two trackers see the same wire, so they agree
    assert (tx_run == rx_run && tx_last == rx_last);
    // strengthening: the monitor and the tracker count the same run
    assert (tx_run == m_run && tx_last == m_last);
  end
endmodule
