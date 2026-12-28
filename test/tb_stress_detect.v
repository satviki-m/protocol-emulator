// The detector alone, fed one waveform from a file ("a b clocks" per line). Like stress.detect(): prints the first decision that
// is known or loadable, else the last one (the twelfth at most).
// Used by sw/model/stress_rtl.py to measure accuracy on the Verilog.
`timescale 1ns/1ns
`default_nettype none
module tb_stress_detect;
  reg clk = 0, rst_n = 0, a = 1, b = 1, start = 0;
  always #1 clk = !clk;

  autodetect dut (
      .clk(clk), .rst_n(rst_n), .pin_a(a), .pin_b(b), .pin_start(1'b0), .pin_calibrate(1'b0),
      .host_start(start), .host_stop(1'b0), .bus_busy(), .bus_addr(), .bus_wdata(), .bus_wr(), .host_takes_over(1'b0),
      .tx_pads(), .confirmed(), .ready(), .tx_request(2'b00), .tx_driving(2'b00), .rx_empty(1'b1), .rx_overflow(1'b0),
      .rx_head(8'd0), .tx_full(1'b0), .move(), .move_byte(), .take(), .active(), .loaded(), .known(), .lost(), .entry(),
      .features(), .unit(), .frame_length());

  reg [1023:0] path;
  integer      fd, va, vb, n, got;

  integer       attempts = 0;
  reg [1023:0]  line = "NONE";
  always @(negedge clk)
    if (dut.state == 4'd6) begin                    // S_CHOOSE: everything about the decision is settled
      $sformat(line, "R %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d %0d", dut.known, dut.entry, dut.features, dut.wanted,
               dut.loadable, dut.clock_is_b, dut.data_falling, dut.period_w, dut.found_length, dut.line_idle,
               dut.unit, dut.clock_half);
      attempts = attempts + 1;
      if (dut.known || dut.loadable || attempts == 12) begin
        $display("%0s", line);
        $finish;
      end
    end

  initial begin
    if (!$value$plusargs("wave=%s", path)) $finish;
    fd = $fopen(path, "r");
    got = $fscanf(fd, "%d %d %d", va, vb, n);
    a = va;  b = vb;
    repeat (4) @(negedge clk);
    rst_n = 1;
    repeat (20) @(negedge clk);
    start = 1;
    @(negedge clk) start = 0;
    while (got == 3) begin
      a = va;  b = vb;
      #(2 * n);
      got = $fscanf(fd, "%d %d %d", va, vb, n);
    end
    $display("%0s", line);
    $finish;
  end
endmodule
