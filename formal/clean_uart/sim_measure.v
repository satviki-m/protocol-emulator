// The proof of clean_uart_proof.v on a real signal: a UART with random bytes, random pauses and random timing errors meets
// everything the proof assumes, and ends in the claim (15 frames, length 10). So the proof is not about nothing.
`default_nettype none
`timescale 1ns/1ns
module sim;
  reg clk = 0;
  always #5 clk = !clk;
  clean_uart_proof top (.clk(clk));
  wire [19:0] width0 = top.dut.width[0];       // (iverilog cannot force from a word of an array)
  wire [7:0]  edges0 = top.dut.edges[0], edges1 = top.dut.edges[1];
  integer T = 520, D = 5, seed = 1, i, b, e, last, bad = 0;
  reg     line = 1, level;
  reg [7:0] value;
  initial begin
    if ($value$plusargs("T=%d", T)) ;
    if ($value$plusargs("D=%d", D)) ;
    if ($value$plusargs("SEED=%d", seed)) ;
    force top.a = line;  force top.t = T;  force top.d = D;
    force top.p_sub = top.dut.sub;             force top.p_units = top.dut.units;       force top.p_width0 = width0;
    force top.p_total = top.dut.ones_total;    force top.p_ones = top.dut.ones;         force top.p_level = top.dut.level;
    force top.p_edges0 = edges0;     force top.p_edges1 = edges1;   force top.p_measured = top.dut.measured;
    force top.p_off_grid = top.dut.off_grid;   force top.p_max_low = top.dut.max_low;   force top.p_best = top.dut.best;
    force top.p_best_index = top.dut.best_index; force top.p_has10 = top.dut.has10;     force top.p_in_frame = top.dut.in_frame;  force top.p_held = top.dut.held;
    force top.p_bits3 = top.dut.frame[3].bits; force top.p_streak3 = top.dut.frame[3].streak; force top.p_strobe = top.dut.strobe;
    force top.p_measure = top.dut.measure;     force top.p_single = top.dut.single;     force top.p_rounded = top.dut.rounded;
    force top.p_near = top.dut.near;  force top.p_learning = top.dut.learning;  force top.p_too_short = top.dut.too_short;
    force top.p_restart_below = top.dut.restart_below;  force top.p_cleared = 1'b1;
    top.past = 0;  top.a_q = 1;  top.cells = 12;  top.phase = 0;  top.pos = 9;  top.age = 12 * T;  top.bits_t = 12 * T;
    // every edge falls on the grid of the edge before it, give or take D clocks
    last = 13;
    while (!top.over) begin
      value = $random(seed);
      for (b = 0; b < 10; b = b + 1) begin
        level = b == 0 ? 1'b0 : b == 9 ? 1'b1 : value[b-1];
        if (level != line) begin
          e = $random(seed) % (D + 1);
          repeat (last * T + e) @(negedge clk);
          line = level;  last = 0;
        end
        last = last + 1;
      end
      if ($random(seed) % 4 == 0) last = last + 12 + {$random(seed)} % 20;
    end
    $display("T=%0d D=%0d: unit %0d, frames %0d, frame length %0d, grid %0d, clocks outside the invariants or assumptions: %0d",
             T, D, top.unit, top.frames, top.frame_length, top.on_grid, bad);
    if (bad != 0 || top.frames != 15 || top.frame_length != 10) begin $display("FAILED"); $finish_and_return(1); end
    $finish;
  end
  // assumptions of the sender, checked clock by clock, and all groups of the invariant
  always @(negedge clk) #1 if (top.past && !top.over) begin
    if ((&top.g) !== 1'b1) begin bad = bad + 1; if (bad < 4) $display("%0t groups %b", $time, top.g); end
    if (top.chg && !(top.a_q ? top.pause || (top.in_time && top.next <= 10) : top.in_time && top.next <= 9)) bad = bad + 1;
    if (!top.chg && !top.a_q && !(top.pos + top.cells < 9 || (top.pos + top.cells == 9 && top.phase < D))) bad = bad + 1;
    if (top.p_edges0 > 12 && !top.single) bad = bad + 1;
  end
endmodule
