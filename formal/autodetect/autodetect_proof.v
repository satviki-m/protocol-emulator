// Safety of the protocol detector's controller (src/autodetect.v), beyond the transmit gate (formal/tx_gate). The
// measurement is free (measure_free.v) and so are all inputs.
//
//   1. It is off unless asked: without P4 high or a host start it never becomes active.
//   2. A host stop takes effect at once, and it stays off until a host start or a reset.
//   3. It writes only the registers it needs, only to configure a disabled engine, never with open drain.
//   4. No program it loads can drive the observed pins: the only output pin it assigns is engine 1's line, to P5.
//   5. A protocol is called known only while a receiver runs whose signature matched the measured features, with the
//      latest frames judged good (formal/known proves what that means). Pads may be pulled only for a signature that
//      matched: I2C, CAN or UART, and only on that protocol's pads.
//   6. Bytes move only from a non-empty to a non-full FIFO, and not at all after the host has taken an engine over.
//   7. After that it does not start listening again by itself, whatever it receives.
`default_nettype none
module autodetect_proof (input wire clk);
  (* anyseq *) wire       rst_n, pin_a, pin_b, pin_start, pin_calibrate, host_start, host_stop, host_takes_over;
  (* anyseq *) wire [1:0] tx_request, tx_driving;
  (* anyseq *) wire       rx_empty, rx_overflow, tx_full;
  (* anyseq *) wire [7:0] rx_head, rx_data;
  (* anyseq *) wire       rx_push, rx_status;
  wire        bus_busy, bus_wr, confirmed, ready, move, take, active, loaded, matched, known, odd, lost;
  wire [6:0]  bus_addr;
  wire [7:0]  bus_wdata, move_byte;
  wire [1:0]  tx_pads;
  wire [3:0]  entry, frame_length;
  wire [15:0] features;
  wire [19:0] unit;

  autodetect dut (.clk(clk), .rst_n(rst_n), .pin_a(pin_a), .pin_b(pin_b), .pin_start(pin_start),
      .pin_calibrate(pin_calibrate), .host_start(host_start), .host_stop(host_stop), .bus_busy(bus_busy),
      .bus_addr(bus_addr), .bus_wdata(bus_wdata), .bus_wr(bus_wr), .host_takes_over(host_takes_over),
      .tx_pads(tx_pads), .confirmed(confirmed), .ready(ready), .tx_request(tx_request), .tx_driving(tx_driving),
      .rx_empty(rx_empty), .rx_overflow(rx_overflow), .rx_head(rx_head), .tx_full(tx_full), .move(move),
      .move_byte(move_byte), .take(take), .active(active), .loaded(loaded), .matched(matched), .odd(odd),
      .rx_push(rx_push), .rx_status(rx_status), .rx_data(rx_data), .known(known), .lost(lost),
      .entry(entry), .features(features), .unit(unit), .frame_length(frame_length));

  // the controller's own state, connected in the .sby script: the invariants that make the proof inductive
  (* keep *) wire [3:0] p_state, p_index;
  (* keep *) wire [4:0] p_step;
  (* keep *) wire [2:0] p_part;
  (* keep *) wire       p_which, p_bridging, p_uart_rate, p_can_rate, p_good_enough;
  (* keep *) wire [2:0]  p_prog, p_matched_prog;
  (* keep *) wire [15:0] p_period, p_standard, p_found;
  (* keep *) wire [3:0]  p_data_bits, p_found_length;
  (* keep *) wire        p_clocked;
  (* keep *) wire [19:0] p_clock_half;
  localparam [3:0] S_BOOT = 0, S_OFF = 1, S_CLEAR = 2, S_LISTEN = 3, S_RATES = 4, S_MATCH = 5, S_CHOOSE = 6,
                   S_LOAD = 7, S_WAIT = 8, S_ENABLE = 9, S_RUN = 10;
  localparam [2:0] L_STOP = 0, L_TABLE = 1, L_SETUP = 2, L_DONE = 3;

  // the signature the reported entry stands for
  wire [15:0] e_mask, e_value;
  wire [2:0]  e_prog;
  wire        e_last;
  autodetect_signatures sig (.index(entry), .mask(e_mask), .value(e_value), .prog(e_prog), .last(e_last));

  // what the register file would hold of the detector's writes: the selected engine and the two enables
  reg       sel = 1'b0;
  reg [1:0] en  = 2'b00;
  always @(posedge clk) begin
    if (!rst_n) begin
      sel <= 1'b0; en <= 2'b00;
    end else if (bus_wr) begin
      if (bus_addr == 7'h02) sel <= bus_wdata[0];
      if (bus_addr == 7'h03) en[sel] <= bus_wdata[0];
    end
  end

  reg f_past = 1'b0;
  reg f_asked = 1'b0;       // P4 was seen high, or the host started it, since reset
  reg f_stopped = 1'b0;     // the host stopped it and has not started it since
  reg f_taken = 1'b0;       // the host took an engine over while a program was running
  initial assume (!rst_n);
  always @(posedge clk) begin
    f_past <= 1'b1;
    if (!rst_n) begin
      f_asked <= 1'b0; f_stopped <= 1'b0; f_taken <= 1'b0;
    end else begin
      if (host_start && !host_stop) f_asked <= 1'b1;
      if (pin_start) f_asked <= 1'b1;
      if (host_stop) f_stopped <= 1'b1; else if (host_start) f_stopped <= 1'b0;
      f_taken <= loaded && (f_taken || host_takes_over);
    end
  end
  // the pin synchronizer of P4, seen from outside
  reg [1:0] f_sync = 2'b00;
  always @(posedge clk) f_sync <= {f_sync[0], pin_start};
  reg f_high_seen = 1'b0;   // some stage may still carry a high level from before the reset
  always @(posedge clk) f_high_seen <= pin_start || f_sync != 2'b00 || (f_high_seen && rst_n);

  always @* if (f_past && rst_n) begin
    // ---- 1, 2 ----
    if (!f_asked && !f_high_seen) assert (!active);
    if (f_stopped) assert (p_state == S_OFF);
    if (!active) assert (!bus_wr && !bus_busy && !move && !take && tx_pads == 2'b00 && !loaded);
    // ---- 3, 4 ----
    if (bus_wr) begin
      assert (bus_busy && active);
      assert (bus_addr >= 7'h02 && (bus_addr <= 7'h24 || bus_addr == 7'h27) && bus_addr != 7'h12 && bus_addr != 7'h13 &&
              bus_addr != 7'h14 && bus_addr != 7'h21 && bus_addr != 7'h22 && bus_addr != 7'h23);
      if (bus_addr == 7'h03) assert (bus_wdata == 8'h00 || bus_wdata == 8'h01 || bus_wdata == 8'h13);
      if (bus_addr >= 7'h04) assert (!en[sel]);                      // configuration only of a stopped engine
      if (bus_addr == 7'h0E) assert (bus_wdata == (sel ? 8'd5 : 8'd31));
      if (bus_addr == 7'h0F || bus_addr == 7'h10 || bus_addr == 7'h27) assert (bus_wdata == 8'd31);
    end
    // ---- 5 ----
    if (matched) assert (entry <= 4'd12 && ((features ^ e_value) & e_mask) == 16'd0);
    if (known)   assert (loaded && matched && p_good_enough);
    if (loaded && matched) assert (p_prog == e_prog || (e_prog == 3'd4 && p_prog == 3'd6));
    if (tx_pads != 2'b00) begin
      assert (loaded && matched);
      assert ((entry == 4'd2 && tx_pads == 2'b11) || (entry == 4'd7 && tx_pads == 2'b01) ||
              (entry == 4'd8 && tx_pads == 2'b10 && p_prog == 3'd4));
    end
    // ---- 6 ----
    assert (!(move && take));
    if (move || take) assert (loaded && !rx_empty && !f_taken);
    if (move) assert (!tx_full);

    // ---- invariants ----
    if (f_taken) assert (!p_bridging);
    if (p_state == S_LISTEN) assert (!p_uart_rate && !p_can_rate);
    if (p_state >= S_RATES && (p_uart_rate || p_can_rate)) assert (p_standard >= 16'd7 && p_standard <= 16'd25000);
    if (matched) assert (p_matched_prog == e_prog);
    if (p_state == S_MATCH && p_step != 0 || p_state == S_CHOOSE) assert (features == p_found);
    if (p_state >= S_LOAD) begin                               // what was chosen, until it runs
      assert (p_prog == 1 || p_prog == 2 || p_prog == 3 || p_prog == 4 || p_prog == 6);
      if (p_prog <= 2) assert (p_clocked && p_clock_half >= 20'd8);
      if (p_prog >= 4) begin
        assert (p_data_bits >= 5 && p_data_bits <= 8 && p_period >= 2 && frame_length == p_data_bits + (p_prog == 6 ? 3 : 2));
        assert (p_prog != 6 || p_data_bits == 8);
      end
      if (matched) assert (p_prog == e_prog || (e_prog == 3'd4 && p_prog == 3'd6));
    end
    assert (p_state <= S_RUN);
    if (p_state == S_MATCH && p_step != 0) assert (p_index <= 4'd12 && !matched);
    if (p_state == S_MATCH) assert (p_step <= 5'd1);
    if (p_state == S_LOAD) begin
      assert (p_part <= L_DONE);
      case (p_part)
        L_STOP:  begin assert (p_step <= 1); if (p_step == 1) assert (sel == p_which); end
        L_TABLE: begin assert (p_step <= 8  && sel == p_which && !en[p_which]); end
        L_SETUP: begin assert (p_step <= 18 && sel == p_which && !en[p_which]); end
        default: begin assert (p_step <= 1 && p_which); if (p_step == 1) assert (sel == 1'b1); end
      endcase
    end
    if (p_state == S_ENABLE) begin assert (p_step <= 2); if (p_step == 1) assert (sel == 1'b0); end
  end

  // ---- 7 ----
  always @(posedge clk)
    if (f_past && rst_n && $past(rst_n && loaded && (f_taken || host_takes_over) && !host_stop && !host_start)) assert (loaded);

  // ---- reaching the interesting states ----
  always @* if (f_past && rst_n) begin
    cover (tx_pads == 2'b11);
    cover (move);
    cover (f_stopped);
    cover (bus_wr && bus_addr == 7'h0E && sel);
  end
endmodule
