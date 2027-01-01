// The proof of clean_watch_proof.v on a real signal, as sim_measure.v does it for the other one: a UART with random bytes,
// pauses and timing errors, and a receiver that hands each byte over in the middle of the stop bit.
`default_nettype none
`timescale 1ns/1ns
module sim;
  reg clk = 0;
  always #5 clk = !clk;
  clean_watch_proof top (.clk(clk));
  wire [3:0] bits3 = top.dut.frame[3].bits;
  integer T = 520, D = 5, U = 524, seed = 1, f, b, e, last, since, bad = 0;
  reg       line = 1, level, got = 0;
  reg [7:0] value, mirrored;
  initial begin
    if ($value$plusargs("T=%d", T)) ;
    if ($value$plusargs("D=%d", D)) ;
    if ($value$plusargs("U=%d", U)) ;
    force top.a = line;  force top.t = T;  force top.d = D;  force top.u = U;  force top.e = U > T ? U - T : T - U;
    force top.got = got; force top.got_byte = top.p_byte;
    force top.p_sub = top.dut.sub;             force top.p_units = top.dut.units;       force top.p_level = top.dut.level;
    force top.p_in_frame = top.dut.in_frame;  force top.p_held = top.dut.held;   force top.p_rounded = top.dut.rounded;   force top.p_near = top.dut.near;
    force top.p_count = top.dut.count;         force top.p_strikes = top.dut.strikes;   force top.p_bits = bits3;
    force top.p_byte = top.dut.byte_r;         force top.p_got = top.dut.got_r;         force top.p_strobe = top.dut.strobe;
    force top.p_stopped = top.dut.stopped;     force top.p_same = top.dut.same;         force top.p_got_now = top.dut.got_now;
    force top.p_fail = top.dut.fail;           force top.p_pass = top.dut.pass;
    top.dut.line_idle = 1;
    top.past = 0;  top.a_q = 1;  top.cells = 10;  top.phase = 0;  top.pos = 9;  top.age = 10 * T;
    last = 13;
    for (f = 0; f < 40; f = f + 1) begin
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
      // in the stop bit, which began (last - 1) bits after the latest edge
      repeat ((last * 2 - 1) * T / 2 + T / 8) @(negedge clk);
      got = 1;  @(negedge clk) got = 0;
      since = (last * 2 - 1) * T / 2 + T / 8 + 1;
      if ($random(seed) % 4 == 0) last = last + 12 + {$random(seed)} % 20;
      // the rest of this level is waited for before the next edge
      repeat (last * T - since) @(negedge clk);
      last = 0;
    end
    $display("T=%0d D=%0d U=%0d: %0d frames begun, %0d counted, %0d strikes, known %0d, clocks outside the invariants or assumptions: %0d",
             T, D, U, top.begun, top.p_count, top.p_strikes, top.good_enough, bad);
    $finish;
  end
  always @(negedge clk) #1 if (top.past) begin
    if ((&top.g) !== 1'b1) begin bad = bad + 1; if (bad < 4) $display("%0t groups %b", $time, top.g); end
    if (top.chg && !(top.a_q ? top.pause || (top.in_time && top.next <= 10) : top.in_time && top.next <= 9)) bad = bad + 1;
    if (got && !(top.due && top.known_edge && top.at >= 9 && top.a_q && !top.chg)) bad = bad + 1;
    if (top.starts && top.known_edge && (top.due || top.p_got_now)) bad = bad + 1;
  end
endmodule
