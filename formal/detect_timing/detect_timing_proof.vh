// Included at the end of detect_measure (formal/detect_timing only). The module computes `counting`, `unit_done` and
// `strobe` from the stored unit; here they are compared with the same three computed from unit1, as they were before,
// in every clock. The counter registers take the same next values if these agree, so by induction the module behaves
// as it did.
//
// Environment, as autodetect.v drives the module: `clear` in the first clock; an input keeps a level for at least 4
// clocks (the glitch filter, proved by filter_proof.v); listening starts in the clock after `clear` and, once ended_listening,
// does not start again without another `clear`; while it listens, nothing is being watched.
  wire        old_counting  = unit1 != SAT;
  wire        old_unit_done = sub_inc == unit1;
  wire [19:0] old_sub2      = !old_counting ? sub1 : old_unit_done ? 20'd0 : sub_inc;
  wire        old_strobe    = old_counting && step && old_sub2 == {1'b0, unit1[19:1]};

  reg started = 1'b0;
  reg cleared = 1'b0;                       // `clear` was high in the previous clock
  reg ended_listening = 1'b0;                       // listening has ended_listening since the last clear
  reg listened = 1'b0;                      // listening has started since the last clear
  reg [2:0] held_in0 = 3'd4;                // clocks input A has had its present level, up to 4
  reg       last_a;
  always @(posedge clk) begin
    started <= 1'b1;
    cleared <= clear;
    last_a  <= a;
    held_in0 <= (a != last_a) ? 3'd1 : (held_in0 == 3'd4) ? 3'd4 : held_in0 + 3'd1;
    if (clear) begin ended_listening <= 1'b0; listened <= 1'b0; end
    else begin
      if (listen) listened <= 1'b1;
      if (listened && !listen) ended_listening <= 1'b1;
    end
  end

  always @* begin
    if (!started) assume (clear);
    if (started && a != last_a) assume (held_in0 == 3'd4);
    if (ended_listening) assume (!listen);
    if (cleared && !clear) assume (run);
    if (run) assume (!watch && !watch_start);
    if (watch_start) assume (load_unit >= 20'd16 && load_unit != SAT);      // proved in formal/autodetect
  end

  // what induction has to know about the state
  wire [2:0] held_now = (a != last_a) ? 3'd0 : held_in0;
  always @(posedge clk)
    if (started) begin
      assert (unit_r >= 20'd4);
      if (unit_r == SAT) assert (sub <= 20'd1);                  // nothing is counted while the unit is unknown
      assert (held_in0 >= 3'd1 && held_in0 <= 3'd4);
      assert (ones_total >= {18'd0, ones, 2'b00});
      assert (ones_total <= {ones, 20'd0} - {20'd0, ones});       // so that the average cannot wrap
      // an edge is counted only while listening; from then until listening stops, the width counter is at least the age
      // of the present level
      if (!clear) begin
        assert (cleared || listened);          // listening follows `clear` at once
        assert (edges[0] == 0 || listened);
        if ((listened || cleared) && !ended_listening) assert (level[0] == last_a);
        if (edges[0] != 0 && !ended_listening) begin
          assert (width[0] >= 20'd1 && width[0] >= {17'd0, held_in0});
        end
      end
    end

  // the claim. The one exception: the averaging of eight single-unit pulses turns "no unit yet" (all ones) into a unit,
  // or a unit into "none". Either needs pulses of about 17 ms, the longest that can be measured; the counter is then one
  // clock off until the next edge.
  always @(posedge clk)
    if (started && !clear && !(refine && (unit_r == SAT || refined == SAT))) begin
      assert (counting == old_counting);
      if (counting && step) assert (unit_done == old_unit_done);
      assert (strobe == old_strobe);
    end

  // the answers that are ready a clock early, for the pulse that ends (the other registers: see the end of detect_measure.v)
  always @(posedge clk)
    if (started) begin
      // the present level is h clocks old: the unit and the count of edges have not changed for as long
      if (listen && edges[0] != 0 && held_in0 >= 3'd2) assert (restart_below == unit_r - (unit_r >> 2));
      if (listen && edges[0] != 0 && held_in0 >= 3'd3) assert (too_short == (wa < unit_r - (unit_r >> 2)));
      if (pulse_a) assert (too_short == (wa < unit_r - (unit_r >> 2)));
      if (pulse_a) assert (learning == (edges[0] <= LEARN_EDGES));
    end

  always @(posedge clk) begin
    cover (started && strobe);
    cover (started && unit_r != SAT && units != 0);
  end
