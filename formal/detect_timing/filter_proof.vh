// Included in autodetect (formal/detect_timing only): the glitch filter's outputs keep a level for at least 4 clocks,
// which is what detect_timing_proof.vh assumes about detect_measure's inputs.
  reg f_started = 1'b0;
  reg [2:0] age_a, age_b;                   // clocks the filtered level has had its present value, up to 4
  reg       was_a, was_b;
  always @* if (!f_started) assume (!rst_n);
  always @(posedge clk) begin
    f_started <= 1'b1;
    was_a <= a;  was_b <= b;
    age_a <= !rst_n ? 3'd0 : (a != was_a) ? 3'd1 : (age_a == 3'd4) ? 3'd4 : age_a + 3'd1;
    age_b <= !rst_n ? 3'd0 : (b != was_b) ? 3'd1 : (age_b == 3'd4) ? 3'd4 : age_b + 3'd1;
  end
  reg f_rst = 1'b0;                         // the previous clock was a reset
  always @(posedge clk) f_rst <= !rst_n;
  always @(posedge clk)
    if (f_started && rst_n && !f_rst) begin
      assert (age_a <= 3'd4 && age_b <= 3'd4);
      if (a != was_a) assert (age_a == 3'd4);       // the value that just ended lasted 4 clocks or more
      else            assert (age_a >= {1'b0, held_a} || age_a == 3'd4);
      if (b != was_b) assert (age_b == 3'd4);
      else            assert (age_b >= {1'b0, held_b} || age_b == 3'd4);
    end
