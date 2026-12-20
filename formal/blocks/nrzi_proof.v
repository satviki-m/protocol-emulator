// Proof: NRZI decoder(encoder(x)) == x for every data stream, and the line toggles exactly on zeros.
`default_nettype none
module nrzi_proof (input wire clk, input wire rst_n, input wire step, input wire data_in);
  wire level, data_out, enc_prev, dec_prev;
  nrzi_encoder enc (.clk(clk), .rst_n(rst_n), .step(step), .data_in(data_in), .level(level), .previous_level(enc_prev));
  nrzi_decoder dec (.clk(clk), .rst_n(rst_n), .step(step), .level(level), .data_out(data_out), .previous_level(dec_prev));
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);
  always @* if (!first) begin
    assert (data_out == data_in);
    assert (enc_prev == dec_prev);                 // strengthening
    assert ((level != enc_prev) == !data_in);          // zero toggles, one holds
  end
endmodule
