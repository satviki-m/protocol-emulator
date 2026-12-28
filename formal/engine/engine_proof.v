// Proof: engine_slice behaves like the golden model below for ANY program table, ANY settings and ANY input.
//
// The table is one arbitrary constant and every input is free on every cycle, so this covers every program, not only
// the shipped ones. The model is written from the word layout (sw/compiler/smc.py) and the protocol rules (NRZI, bit
// stuffing, CRC); it has its own copy of every register and reads nothing from the engine to compute its next state.
// Compared: state, dwell count, both counters, the three pins, both shift registers, both pipelines, and the host
// handshakes (pop, rx_push, rx_data, bit_sent).
// Not covered here: table memory, FIFOs, tick generator, input synchronisers, pins and host interface (engine_block and up).
`default_nettype none
module engine_proof #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 24
) (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso,
    input wire       miso2,
    input wire       resync_en
);
  // any program and any settings, constant while the engine runs
  (* anyconst *) wire [NS*W-1:0] tbl;
  (* anyconst *) wire        stuff_en, only_ones, nrzi_en, crc_invert;
  (* anyconst *) wire [3:0]  limit;
  (* anyconst *) wire [4:0]  width;
  (* anyconst *) wire [15:0] poly, init, residue;
  // the pulse-timer settings are free in every cycle: the host may write them while the engine runs (the engine
  // sees a change one clock later: long_pulse and timeout compare with the settings of the clock before)
  (* anyseq *) wire [7:0]    pulse_long, pulse_timeout;
  (* anyseq *) wire          pulse_rx;
  (* anyseq *) wire [7:0]    match_byte, match_mask;      // MATCH and MASK: also writable at any time

  wire             pop, bit_sent, rx_push, line, sck, cs_n;
  wire [2:0]       drive;
  wire [7:0]       rx_data, sh_o, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell_o;
  wire [22:0]      rx_state_o;
  wire [24:0]      tx_state_o;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(tbl), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(miso2),
      .stuff_en(stuff_en), .nrzi_en(nrzi_en), .stuff_limit(limit), .stuff_only_ones(only_ones), .resync_en(resync_en),
      .crc_width(width), .crc_poly(poly), .crc_init(init), .crc_residue(residue), .crc_invert(crc_invert),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(pulse_rx),
      .match_byte(match_byte), .match_mask(match_mask),
      .pop(pop), .bit_sent(bit_sent), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n), .drive(drive),
      .state(state), .c0(c0), .c1(c1), .dwell_o(dwell_o), .sh_o(sh_o), .rx_o(rx_o), .rx_state_o(rx_state_o),
      .tx_state_o(tx_state_o));

  // Engine registers with no port: the transmit NRZI level and the pulse timer. run.sh connects these wires to them,
  // because induction needs to know that they match the model's.
  (* keep *) wire probe_tx_prev;
  (* keep *) wire probe_seen;
  (* keep *) wire [7:0] probe_timer, probe_width;

  // ============================================ golden model ============================================
  reg [ABITS-1:0] m_state;
  reg [4:0]       m_dwell;                      // ticks still to wait before the arcs are looked at
  reg             m_line, m_sck, m_cs;
  reg [2:0]       m_drv;                // {cs, sck, line}: 0 after pin action 3 (release), 1 after 1 or 2
  reg [3:0]       m_c0, m_c1;
  reg [7:0]       m_sh, m_rx;
  reg [3:0]       m_left;                       // bits of m_sh still to be sent by send_raw / send_data
  reg [15:0]      t_crc;  reg [3:0] t_run;  reg t_last, t_prev;            // transmit: CRC, stuffing run, NRZI level
  reg [15:0]      x_crc;  reg [3:0] x_run;  reg x_last, x_prev, x_err;     // receive: the same, plus the stuffing error
  reg             m_miso_q;
  reg             m_seen;                       // pulse timer: an input edge since the state was entered,
  reg [7:0]       m_timer, m_width;             // ticks since the last edge, and between the last two
  reg [7:0]       m_plong, m_ptime;             // pulse_long and pulse_timeout one clock ago

  wire       m_edge  = (miso != m_miso_q);
  wire [8:0] m_sum   = m_timer + (tick ? 9'd1 : 9'd0);
  wire [7:0] m_ticks = m_sum[8] ? 8'hFF : m_sum[7:0];                   // stops at 255
  wire       m_long  = (m_width >= m_plong);
  wire       m_level = pulse_rx ? m_long : miso;                        // what `sample` and the receive ops take

  wire [15:0] mask = 16'hFFFF >> (5'd16 - width);

  // ---- arcs: the first of the two conditional arcs that is true, else the default ----
  wire [W-1:0] m_word = tbl[m_state*W +: W];
  wire t_due = stuff_en && (t_run >= limit);

  // conditions are 5 bits: the top bit of arc 0's and arc 1's sits in the default arc's condition field
  function holds(input [4:0] cond);
    case (cond)
      5'd0:    holds = 1'b1;                    // always
      5'd1:    holds = (m_c0 == 4'd0);          // c0_zero
      5'd2:    holds = tx_valid;                // tx_nonempty
      5'd4:    holds = m_rx[0];                 // rx_lsb
      5'd5:    holds = (m_rx[0] != m_line);     // arb_lost
      5'd6:    holds = t_due;                   // stuff_due
      5'd7:    holds = !miso;                   // in_low
      5'd8:    holds = miso;                    // in_high
      5'd9:    holds = (m_c1 == 4'd0);          // c1_zero
      5'd10:   holds = !miso && !miso2;         // se0
      5'd11:   holds = !miso2;                  // in2_low
      5'd12:   holds = miso2;                   // in2_high
      5'd13:   holds = m_seen;                  // edge
      5'd14:   holds = m_long;                  // long_pulse
      5'd15:   holds = (m_timer >= m_ptime);     // timeout
      5'd16:   holds = (x_crc == (residue & mask));   // crc_ok
      5'd17:   holds = x_err;                   // stuff_error
      5'd18:   holds = (((m_rx ^ match_byte) & match_mask) == 8'd0);   // rx_match
      default: holds = 1'b0;                    // never, and codes with no condition
    endcase
  endfunction

  wire [AW-1:0]    arc0 = m_word[0 +: AW], arc1 = m_word[AW +: AW], arc2 = m_word[2*AW +: AW];
  wire [4:0]       c0f  = {arc2[ABITS],     arc0[ABITS +: 4]};
  wire [4:0]       c1f  = {arc2[ABITS + 1], arc1[ABITS +: 4]};
  wire [ABITS-1:0] go   = holds(c0f) ? arc0[ABITS-1:0] :
                          holds(c1f) ? arc1[ABITS-1:0] : arc2[ABITS-1:0];

  // ---- fields of the state being entered ----
  wire [W-1:0] e_word  = tbl[go*W +: W];
  wire [1:0]   e_ctr   = e_word[3*AW +: 2];
  wire [1:0]   e_pline = e_word[3*AW+2 +: 2];
  wire [1:0]   e_psck  = e_word[3*AW+4 +: 2];
  wire [1:0]   e_pcs   = e_word[3*AW+6 +: 2];
  wire [3:0]   e_op    = e_word[3*AW+8 +: 4];
  wire [4:0]   e_dwell = e_word[3*AW+12 +: 5];
  wire [3:0]   e_cval  = e_word[3*AW+17 +: 4];
  wire [2:0]   e_c1op  = e_word[3*AW+21 +: 3];

  wire enter   = tick && (m_dwell == 5'd0);     // a state is entered at this clock edge
  wire is_send = (e_op >= 4'd8) && (e_op <= 4'd11);
  wire takes   = (e_op == 4'd8) || (e_op == 4'd9);            // send_raw / send_data consume a data bit
  wire is_recv = (e_op == 4'd12) || (e_op == 4'd13);

  // ---- transmit: data bit, CRC bit or stuff bit -> NRZI -> line ----
  wire refill  = takes && (m_left == 4'd0);
  wire databit = refill ? tx_data[7] : m_sh[7];
  wire crcbit  = t_crc[width - 5'd1] ^ crc_invert;
  wire stuffv  = only_ones ? 1'b0 : !t_last;
  wire wbit    = (e_op == 4'd10) ? crcbit : (e_op == 4'd11) ? stuffv : databit;
  wire nrz     = wbit ? t_prev : !t_prev;
  wire level   = nrzi_en ? nrz : wbit;
  wire t_fb    = t_crc[width - 5'd1] ^ databit;

  // ---- receive: input level -> NRZI decode -> drop stuff bits -> CRC ----
  wire x_due  = stuff_en && (x_run >= limit);
  wire x_bit  = nrzi_en ? (m_level == x_prev) : m_level;
  wire x_data = is_recv && !x_due;              // this wire bit is a data bit, not a stuff bit
  wire x_bad  = is_recv && x_due && (x_bit != (only_ones ? 1'b0 : !x_last));
  wire x_fb   = x_crc[width - 5'd1] ^ x_bit;

  // ---- resync: an input edge while waiting in a receive state puts the next sample half a bit after the edge ----
  wire [3:0] cur_op = m_word[3*AW+8 +: 4];
  wire resync = resync_en && (miso != m_miso_q) && (cur_op == 4'd12 || cur_op == 4'd13) && !enter;

  // reset applies state 0's pin actions; pins it does not mention are line=1, sck=0, cs_n=1
  wire [W-1:0] zero = tbl[0 +: W];

  always @(posedge clk) begin
    m_miso_q <= miso;
    m_plong  <= pulse_long;
    m_ptime  <= pulse_timeout;
    if (!rst_n) begin
      m_seen <= 0; m_timer <= 0; m_width <= 0;
      m_state <= 0;
      m_dwell <= zero[3*AW+12 +: 5];
      m_line  <= (zero[3*AW+2 +: 2] != 2'd1);
      m_sck   <= (zero[3*AW+4 +: 2] == 2'd2);
      m_cs    <= (zero[3*AW+6 +: 2] != 2'd1);
      m_drv   <= {zero[3*AW+6 +: 2] != 2'd3, zero[3*AW+4 +: 2] != 2'd3, zero[3*AW+2 +: 2] != 2'd3};
      m_c0 <= 0; m_c1 <= 0; m_sh <= 0; m_left <= 0; m_rx <= 0;
      t_crc <= init & mask; t_run <= 0; t_last <= 0; t_prev <= 1;
      x_crc <= init & mask; x_run <= 0; x_last <= 0; x_prev <= 1; x_err <= 0;
    end else begin
      m_seen  <= m_edge || (m_seen && !enter);
      m_timer <= m_edge ? 8'd0 : m_ticks;
      if (m_edge) m_width <= m_ticks;
      if (tick && m_dwell != 5'd0) m_dwell <= m_dwell - 5'd1;
      if (enter) begin
        m_state <= go;
        m_dwell <= e_dwell;

        // pin actions (a block operation that drives the line, below, wins)
        if (e_pline == 2'd1) m_line <= 1'b0;
        if (e_pline == 2'd2) m_line <= 1'b1;
        if (e_psck  == 2'd1) m_sck  <= 1'b0;
        if (e_psck  == 2'd2) m_sck  <= 1'b1;
        if (e_pcs   == 2'd1) m_cs   <= 1'b0;
        if (e_pcs   == 2'd2) m_cs   <= 1'b1;
        if (e_pline == 2'd3) m_drv[0] <= 1'b0; else if (e_pline != 2'd0) m_drv[0] <= 1'b1;
        if (e_psck  == 2'd3) m_drv[1] <= 1'b0; else if (e_psck  != 2'd0) m_drv[1] <= 1'b1;
        if (e_pcs   == 2'd3) m_drv[2] <= 1'b0; else if (e_pcs   != 2'd0) m_drv[2] <= 1'b1;

        // block operation
        if (e_op == 4'd1) begin                                     // pull: new byte, new frame
          m_sh <= tx_data; m_left <= 4'd8;
          t_crc <= init & mask; t_run <= 0; t_last <= 0; t_prev <= 1;
        end
        if (e_op == 4'd2) begin m_line <= m_sh[0]; m_sh <= m_sh >> 1; end       // shift_out, LSB first
        if (e_op == 4'd3) begin m_line <= m_sh[7]; m_sh <= m_sh << 1; end       // shift_out_msb
        if (e_op == 4'd4) m_rx <= {m_rx[6:0], m_level};                         // sample
        if (is_send) begin
          m_line <= level;
          t_prev <= nrz;               // advances on every bit sent, also with NRZI off
          if (stuff_en) begin
            t_last <= wbit;
            t_run  <= only_ones ? (wbit ? t_run + 4'd1 : 4'd0) : (wbit == t_last ? t_run + 4'd1 : 4'd1);
          end
          if (e_op == 4'd9)  t_crc <= (((t_crc << 1) & mask) ^ (t_fb ? poly & mask : 16'd0));   // send_data
          if (e_op == 4'd10) t_crc <= (t_crc << 1) & mask;                                      // send_crc
        end
        if (takes) begin
          m_sh   <= refill ? {tx_data[6:0], 1'b0} : m_sh << 1;
          m_left <= refill ? 4'd7 : m_left - 4'd1;
        end
        if (is_recv) begin
          x_prev <= m_level;
          if (stuff_en) begin
            x_last <= x_bit;
            x_run  <= only_ones ? (x_bit ? x_run + 4'd1 : 4'd0) : (x_bit == x_last ? x_run + 4'd1 : 4'd1);
          end
          if (x_bad) x_err <= 1'b1;
          if (x_data) m_rx <= {m_rx[6:0], x_bit};
          if (x_data && e_op == 4'd13) x_crc <= (((x_crc << 1) & mask) ^ (x_fb ? poly & mask : 16'd0));
        end
        if (e_op == 4'd14) begin                                    // rx_start
          x_crc <= init & mask; x_run <= 0; x_last <= 0; x_prev <= 1; x_err <= 0;
        end

        // counters
        if (e_ctr == 2'd1) m_c0 <= e_cval;
        if (e_ctr == 2'd2 && !(is_recv && !x_data)) m_c0 <= m_c0 - 4'd1;        // a stuff bit is not counted
        if (e_ctr == 2'd3) m_c0 <= m_c0 + 4'd1;
        if (e_c1op == 3'd1) m_c1 <= e_cval;
        if (e_c1op == 3'd2) m_c1 <= m_c1 - 4'd1;
        if (e_c1op == 3'd3) m_c1 <= m_c1 + 4'd1;
        if (e_c1op == 3'd4) m_c1 <= m_rx[3:0];
        if (e_c1op == 3'd5) m_c1 <= m_sh[3:0];
      end
      if (resync) m_dwell <= m_word[3*AW+12 +: 5] >> 1;
    end
  end

  // ============================================ properties ============================================
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);
  always @* assume (width >= 5'd1 && width <= 5'd16);

  always @* if (!first) begin
    assert (state == m_state);
    assert (dwell_o == m_dwell);
    assert (line == m_line && sck == m_sck && cs_n == m_cs);
    assert (drive == m_drv);
    assert (c0 == m_c0);
    assert (c1 == m_c1);
    assert (sh_o == m_sh);
    assert (rx_o == m_rx);
    assert (tx_state_o == {m_left, t_crc, t_run, t_last});
    assert (probe_tx_prev == t_prev);
    assert (probe_seen == m_seen && probe_timer == m_timer && probe_width == m_width);
    assert (rx_state_o == {x_err, x_crc, x_run, x_last, x_prev});

    // host handshakes
    assert (pop == (rst_n && enter && (e_op == 4'd1 || refill)));
    assert (bit_sent == (enter && is_send));
    assert (rx_push == (rst_n && enter && (e_op == 4'd5 || e_op == 4'd6 || e_op == 4'd7 || e_op == 4'd15)));
    if (rx_push) assert (rx_data == ((e_op == 4'd15) ? {6'd0, x_err, x_crc == (residue & mask)} :
                                     (e_op == 4'd6)  ? {4'd0, m_c0} :
                                     (e_op == 4'd7)  ? m_width : m_rx));
  end

`ifdef COVER
  // not vacuous: the model and the engine reach the interesting cases together
  always @* if (!first && rst_n) begin
    cover (pop && refill);                                  // the shifter refills itself from the host
    cover (enter && e_op == 4'd11 && t_due);                // a stuff bit is sent when due
    cover (enter && e_op == 4'd10 && nrzi_en);              // a CRC bit goes out through NRZI
    cover (enter && e_pline == 2'd3 && e_op == 4'd2 && m_sh[0] != m_line);   // released, and shift_out changes the value
    cover (enter && !m_drv[1] && e_psck == 2'd2);           // a released sck is driven again
    cover (rx_push && e_op == 4'd15 && x_err);              // a stuffing error reaches the host
    cover (resync && m_dwell > 5'd4);                       // an edge pulls the sample point in
    cover (state != 0 && c1 == 4'd5);
    // the pulse timer: each condition takes an arc, each path that uses a pulse width is taken
    cover (enter && c0f == 5'd13 && m_seen);                   // an edge since entry
    cover (enter && c0f == 5'd14 && m_long && m_width != 0);   // a long pulse
    cover (enter && c0f == 5'd15 && m_timer >= m_ptime && m_timer != 0);   // a timeout
    cover (enter && c0f == 5'd16 && x_crc == (residue & mask) && x_crc != 0);    // crc_ok on a CRC that moved
    cover (enter && c0f == 5'd17 && x_err);                    // a stuffing error
    cover (enter && c0f == 5'd18 && m_rx != 8'd0 && match_mask[0] && match_mask[7]);   // rx_match on a received byte
    cover (enter && c0f == 5'd18 && holds(5'd18) && m_rx != match_byte);              // a match only thanks to the mask
    cover (rx_push && e_op == 4'd7 && m_width > 8'd1);                      // push_time
    cover (enter && e_op == 4'd4 && pulse_rx && m_long != miso);            // sample takes the pulse, not the pin
    cover (enter && is_recv && pulse_rx && m_long != miso);                 // and so do the receive ops
    cover (enter && m_edge && m_seen);                                      // an edge in the clock a state is entered
  end
`endif
endmodule
