// Vertical-slice engine: extended state machine + 8-bit TX shifter + 8-bit RX shifter + three output pins
// (line = UART TX / SPI MOSI, sck, cs_n) + one input pin (miso) + host handshakes.
// Simple (golden-style) implementation; the table is an input so the same RTL is used for any program.
// Word layout is defined in sw/compiler/smc.py.
`default_nettype none
module engine_slice #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 24
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            tick,
    input  wire [NS*W-1:0] tbl,
    input  wire            tx_valid,   // host has a byte ready
    input  wire [7:0]      tx_data,
    input  wire            miso,
    input  wire            miso2,      // second input pin (USB: the other data line)
    input  wire            stuff_en,   // pipeline switches (from the engine's control register)
    input  wire            nrzi_en,
    input  wire [3:0]      stuff_limit,      // stuffing rule: run length that makes a stuff bit due (CAN 5, USB 6)
    input  wire            stuff_only_ones,  // count only runs of ones (USB) instead of either value (CAN)
    input  wire            resync_en,  // receive states re-align their sampling point on every input edge
    input  wire [4:0]      crc_width,  // CRC settings: width 1..16, polynomial, start value, value a good frame leaves, sent inverted
    input  wire [15:0]     crc_poly,
    input  wire [15:0]     crc_init,
    input  wire [15:0]     crc_residue,
    input  wire            crc_invert,
    input  wire [7:0]      pulse_long,    // the last input pulse counts as long from this many ticks
    input  wire [7:0]      pulse_timeout, // ticks without an input edge after which `timeout` holds
                                          // (a change to either is seen one clock later: the comparisons are registered)
    input  wire            pulse_rx,      // receive ops and `sample` take "was the last pulse long?" instead of the input pin
    input  wire [7:0]      match_byte,    // `rx_match` holds when rx equals match_byte in the bits set in match_mask
    input  wire [7:0]      match_mask,
    output wire            pop,        // engine consumes tx_data this cycle
    output wire            bit_sent,   // a send_* op runs this cycle (observation point for the checks)
    output wire            rx_push,    // engine hands rx_data to the host this cycle
    output wire [7:0]      rx_data,
    output reg             line,
    output reg             sck,
    output reg             cs_n,
    output reg  [2:0]      drive,      // {cs_n, sck, line}: 1 = driven, 0 = released by pin action 3 (the value is kept)
    output reg  [ABITS-1:0] state,
    output reg  [3:0]      c0,
    output reg  [3:0]      c1,         // second counter (variable-length fields: set from a received length, counts bytes)
    output wire [4:0]      dwell_o,    // exposed for the proof only
    output wire [7:0]      sh_o,
    output wire [7:0]      rx_o,
    output wire [22:0]     rx_state_o, // {stuff error seen, receive pipeline state}: for the proof only
    output wire [24:0]     tx_state_o  // {bits left in the shift register, transmit pipeline state}: for the proof only
);
  reg [4:0] dwell_cnt;
  reg [7:0] sh;
  reg [3:0] sh_count;          // bits left in sh for the send_* ops (0: the next send takes a fresh byte from the host)
  reg [7:0] rx;
  assign dwell_o = dwell_cnt;
  assign sh_o = sh;
  assign rx_o = rx;

  // The table word of the current state, kept in its own register. It is loaded from the word that is read for the next
  // state anyway, so a step needs only one table read in series instead of two (the slow path at 60 MHz). The table can
  // only be written while the engine is in reset, so the copy cannot go stale.
  /* verilator lint_off UNUSEDSIGNAL */
  reg [W-1:0] cur;
  /* verilator lint_on UNUSEDSIGNAL */
  // Conditions are 5 bits (codes 0..31): the low 4 bits sit in the arc, the top bit in the default arc's unused condition
  // field (bit ABITS of it for arc 0, bit ABITS+1 for arc 1). Codes without a condition below are never true.
  // 0 always, 1 c0==0, 2 tx_nonempty, 3 never, 4 rx_lsb (last sampled input bit), 5 arb_lost (last sampled bit != driven line),
  // 6 stuff_due (stuffer wants a stuff bit next), 7 in_low (input pin is 0), 8 in_high (input pin is 1), 9 c1_zero, 10 se0 (both inputs low), 11 in2_low, 12 in2_high,
  // 13 edge (input edge since this state was entered), 14 long_pulse, 15 timeout,
  // 16 crc_ok (the receive CRC equals the residue), 17 stuff_error (a stuffing error since the last rx_start),
  // 18 rx_match (rx equals MATCH in the bits set in MASK)
  wire pipe_stuff_due;
  wire rx_crc_ok;
  reg  stuff_error_seen;                                  // sticky until the next rx_start

  // ---- pulse timer: ticks between input edges, for protocols that carry data in pulse widths ----
  // `timer` counts ticks since the last edge (and stops at 255); at an edge it is saved in `width`.
  reg       miso_q;
  reg       edge_seen;                  // an edge since the current state was entered
  reg [7:0] timer, width;
  wire      edge_now   = (miso != miso_q);
  wire [7:0] timer_next = (tick && timer != 8'hFF) ? timer + 8'd1 : timer;
  // The two comparisons are made one clock early, on the values timer and width are about to take, and kept in
  // flip-flops: they are on the path into the arc choice, which has to settle within one clock (timing).
  // long_pulse: width is at least pulse_long; timed_out: timer is at least pulse_timeout; both with the settings of one
  // clock ago.
  reg       long_pulse, timed_out;
  wire      rx_level   = pulse_rx ? long_pulse : miso;

  wire [15:0] cv_lo = {timed_out, long_pulse, edge_seen, miso2, !miso2, (!miso && !miso2), (c1 == 4'd0), miso, !miso, pipe_stuff_due, (rx[0] ^ line), rx[0], 1'b0, tx_valid, (c0 == 4'd0), 1'b1};
  wire [15:0] cv_hi = {13'd0, (((rx ^ match_byte) & match_mask) == 8'd0), stuff_error_seen, rx_crc_ok};                                    // codes 16..31
  wire [31:0] cv    = {cv_hi, cv_lo};

  wire [AW-1:0] a0 = cur[0*AW +: AW];
  wire [AW-1:0] a1 = cur[1*AW +: AW];
  /* verilator lint_off UNUSEDSIGNAL */
  wire [AW-1:0] a2 = cur[2*AW +: AW];                           // its top two condition bits are unused
  /* verilator lint_on UNUSEDSIGNAL */
  wire [4:0] cond0 = {a2[ABITS],     a0[ABITS +: 4]};
  wire [4:0] cond1 = {a2[ABITS + 1], a1[ABITS +: 4]};
  wire [ABITS-1:0] next = cv[cond0] ? a0[ABITS-1:0] :
                          cv[cond1] ? a1[ABITS-1:0] : a2[ABITS-1:0];

  // Read the next state's word: one select line per state, then an AND-OR per bit. Written out by hand because
  // `tbl[next*W +: W]` synthesizes to a multiplier and a barrel shifter, far too slow for 60 MHz in this process.
  wire [NS-1:0] sel;
  /* verilator lint_off UNUSEDSIGNAL */
  wire [W-1:0]  nw;
  /* verilator lint_on UNUSEDSIGNAL */
  genvar s, b;
  generate
    for (s = 0; s < NS; s = s + 1) begin : decode
      assign sel[s] = (next == s);
    end
    for (b = 0; b < W; b = b + 1) begin : read
      wire [NS-1:0] column;
      for (s = 0; s < NS; s = s + 1) begin : row
        assign column[s] = tbl[s*W + b] & sel[s];
      end
      assign nw[b] = |column;
    end
  endgenerate

  wire [1:0]   nw_ctr   = nw[3*AW +: 2];
  wire [1:0]   nw_pline = nw[3*AW+2 +: 2];
  wire [1:0]   nw_psck  = nw[3*AW+4 +: 2];
  wire [1:0]   nw_pcs   = nw[3*AW+6 +: 2];
  wire [3:0]   nw_blk   = nw[3*AW+8 +: 4];
  wire [4:0]   nw_dwell = nw[3*AW+12 +: 5];
  wire [3:0]   nw_cval  = nw[3*AW+17 +: 4];
  wire [2:0]   nw_c1op  = nw[3*AW+21 +: 3];

  // Pins at reset: state 0's pin actions apply (like entering state 0); unspecified pins default to line=1, sck=0, cs_n=1.
  /* verilator lint_off UNUSEDSIGNAL */
  wire [W-1:0] w0 = tbl[0 +: W];
  /* verilator lint_on UNUSEDSIGNAL */
  wire         r_line = (w0[3*AW+2 +: 2] == 2'd1) ? 1'b0 : 1'b1;
  wire         r_sck  = (w0[3*AW+4 +: 2] == 2'd2) ? 1'b1 : 1'b0;
  wire         r_cs   = (w0[3*AW+6 +: 2] == 2'd1) ? 1'b0 : 1'b1;
  // Pin action 3 releases a signal: the engine stops driving it and the pin matrix turns its output off (P11..P18).
  // Actions 1 and 2 drive it again. Ops that change `line` (shift_out, send_*) change its value only.
  wire [2:0]   r_drive = {w0[3*AW+6 +: 2] != 2'd3, w0[3*AW+4 +: 2] != 2'd3, w0[3*AW+2 +: 2] != 2'd3};

  wire evaluate = tick && (dwell_cnt == 0);

  // ---- send_* block ops: the next bit goes through CRC -> stuffing -> NRZI and sets the line pin ----
  // send_raw / send_data take the next bit from the top of the shift register; send_crc / send_stuff ignore it.
  // The bit stream is continuous: when the shift register runs dry (sh_count == 0) the next send_raw/send_data takes
  // the first bit straight from the host's next byte (and pops it), so the program never pauses between bytes.
  wire pipe_send    = evaluate && (nw_blk[3:2] == 2'b10);     // block ops 8..11
  wire sends_a_bit  = pipe_send && (nw_blk[1] == 1'b0);       // send_raw / send_data take a data bit
  wire refill       = sends_a_bit && (sh_count == 4'd0);
  wire pull_now     = evaluate && (nw_blk == 4'd1);
  wire data_bit_now = refill ? tx_data[7] : sh[7];
  wire pipe_level;
  wire [20:0] tx_pipe_state;
  assign tx_state_o = {sh_count, tx_pipe_state};
  assign bit_sent = pipe_send;
  tx_pipeline pipe (
      .clk(clk), .rst_n(rst_n), .restart(pull_now), .send(pipe_send), .kind(nw_blk[1:0]), .data_bit(data_bit_now),
      .stuff_en(stuff_en), .stuff_limit(stuff_limit), .stuff_only_ones(stuff_only_ones), .nrzi_en(nrzi_en),
      .crc_width(crc_width), .crc_poly(crc_poly), .crc_init(crc_init), .crc_invert(crc_invert),
      .level(pipe_level), .stuff_due(pipe_stuff_due), .state_o(tx_pipe_state));
  assign pop     = rst_n && (pull_now || refill);
  assign rx_push = rst_n && evaluate && (nw_blk == 4'd5 || nw_blk == 4'd6 || nw_blk == 4'd7 || nw_blk == 4'd15);

  // ---- recv_* block ops: the input pin goes through NRZI decode -> stuff-bit removal -> CRC check ----
  //   recv_raw (12)     take a bit (not part of the CRC);  recv_data (13)  take a bit that is part of the CRC
  //   rx_start (14)     start of a frame: reset the receive pipeline;  push_status (15)  hand {stuff error, CRC ok} to the host
  // Data bits shift into rx (first bit received ends up in the top after 8). A stuff bit is dropped, and in a receive
  // state `c0--` only counts real data bits, so a program just counts "8 bits" however many stuff bits come in.
  wire is_recv_op   = (nw_blk == 4'd12) || (nw_blk == 4'd13);
  wire recv_now     = evaluate && is_recv_op;
  wire rx_start_now = evaluate && (nw_blk == 4'd14);
  wire rx_valid, rx_bit, rx_err;
  wire [21:0] rx_pipe_state;
  rx_pipeline rx_pipe (
      .clk(clk), .rst_n(rst_n), .restart(rx_start_now), .step(recv_now), .level(rx_level),
      .stuff_en(stuff_en), .stuff_limit(stuff_limit), .stuff_only_ones(stuff_only_ones), .nrzi_en(nrzi_en), .crc_en(nw_blk == 4'd13),
      .crc_width(crc_width), .crc_poly(crc_poly), .crc_init(crc_init), .crc_residue(crc_residue),
      .data_valid(rx_valid), .data_bit(rx_bit), .stuff_error(rx_err), .crc_ok(rx_crc_ok), .state_o(rx_pipe_state));
  always @(posedge clk)
    if (!rst_n || rx_start_now) stuff_error_seen <= 1'b0;
    else if (recv_now && rx_err) stuff_error_seen <= 1'b1;
  assign rx_state_o = {stuff_error_seen, rx_pipe_state};
  assign rx_data = (nw_blk == 4'd15) ? {6'd0, stuff_error_seen, rx_crc_ok} :
                   (nw_blk == 4'd7)  ? width :                                  // push_time
                   (nw_blk == 4'd6)  ? {4'd0, c0} : rx;            // push_status / push_c0 / push

  // ---- resync: an input edge inside a receive state restarts the wait for the next sample at the middle of the bit ----
  // (a state of dwell D samples every D+1 ticks; edges come at bit boundaries, half a bit after the sample. The wait is
  // shortened for a fast sender and lengthened for a slow one: either way the next sample is half a bit after the edge.)
  always @(posedge clk) miso_q <= miso;
  wire [4:0] cur_dwell = cur[3*AW+12 +: 5];
  wire [4:0] cur_half  = cur_dwell >> 1;
  wire cur_is_recv     = (cur[3*AW+8 +: 4] == 4'd12) || (cur[3*AW+8 +: 4] == 4'd13);
  wire resync_now      = resync_en && edge_now && cur_is_recv && !evaluate;

  initial begin
    state = 0; line = 1; sck = 0; cs_n = 1; drive = 3'b111; c0 = 0; c1 = 0; dwell_cnt = 0; sh = 0; sh_count = 0; rx = 0; edge_seen = 0; timer = 0; width = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state     <= 0;
      cur       <= w0;
      line      <= r_line;
      sck       <= r_sck;
      cs_n      <= r_cs;
      drive     <= r_drive;
      c0        <= 0;
      c1        <= 0;
      sh        <= 0;
      sh_count  <= 0;
      rx        <= 0;
      dwell_cnt <= tbl[3*AW+12 +: 5];  // dwell of state 0
    end else if (tick) begin
      if (dwell_cnt != 0) begin
        dwell_cnt <= dwell_cnt - 1'b1;
      end else begin
        state     <= next;
        cur       <= nw;
        dwell_cnt <= nw_dwell;
        if (nw_pline == 2'd1) line <= 1'b0; else if (nw_pline == 2'd2) line <= 1'b1;
        if (nw_psck  == 2'd1) sck  <= 1'b0; else if (nw_psck  == 2'd2) sck  <= 1'b1;
        if (nw_pcs   == 2'd1) cs_n <= 1'b0; else if (nw_pcs   == 2'd2) cs_n <= 1'b1;
        if (nw_pline != 2'd0) drive[0] <= (nw_pline != 2'd3);
        if (nw_psck  != 2'd0) drive[1] <= (nw_psck  != 2'd3);
        if (nw_pcs   != 2'd0) drive[2] <= (nw_pcs   != 2'd3);
        case (nw_blk)
          4'd1: begin sh <= tx_data; sh_count <= 4'd8; end
          4'd2: begin line <= sh[0]; sh <= {1'b0, sh[7:1]}; end        // LSB first
          4'd3: begin line <= sh[7]; sh <= {sh[6:0], 1'b0}; end        // MSB first
          4'd4: rx <= {rx[6:0], rx_level};                              // sample MISO
          4'd12, 4'd13: if (rx_valid) rx <= {rx[6:0], rx_bit};          // recv_raw / recv_data
          4'd8, 4'd9: begin                                                    // send_raw / send_data: consume a data bit
            line <= pipe_level;
            if (refill) begin sh <= {tx_data[6:0], 1'b0}; sh_count <= 4'd7; end
            else        begin sh <= {sh[6:0], 1'b0};      sh_count <= sh_count - 4'd1; end
          end
          4'd10, 4'd11: line <= pipe_level;                                    // send_crc / send_stuff: shift register untouched
          default: ;
        endcase
        case (nw_ctr)
          2'd1: c0 <= nw_cval;
          2'd2: if (!(is_recv_op && !rx_valid)) c0 <= c0 - 1'b1;        // in a receive state only data bits count
          2'd3: c0 <= c0 + 1'b1;
          default: ;
        endcase
        case (nw_c1op)
          3'd1: c1 <= nw_cval;
          3'd2: c1 <= c1 - 1'b1;
          3'd3: c1 <= c1 + 1'b1;
          3'd4: c1 <= rx[3:0];                                          // `c1 = rx`: a length that was just received
          3'd5: c1 <= sh[3:0];                                          // `c1 = sh`: a length the host just sent
          default: ;
        endcase
      end
    end
    if (rst_n && resync_now) dwell_cnt <= cur_half;       // overrides the countdown above
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      edge_seen  <= 1'b0;
      timer      <= 8'd0;
      width      <= 8'd0;
      timed_out  <= (pulse_timeout == 8'd0);              // timer becomes 0
      long_pulse <= (pulse_long == 8'd0);                 // width becomes 0
    end else begin
      edge_seen <= edge_now || (edge_seen && !evaluate);  // an edge in the clock a state is entered is kept for it
      if (edge_now) begin
        width      <= timer_next;
        timer      <= 8'd0;
        long_pulse <= (timer_next >= pulse_long);
        timed_out  <= (pulse_timeout == 8'd0);
      end else begin
        timer      <= timer_next;
        long_pulse <= (width >= pulse_long);
        timed_out  <= (timer_next >= pulse_timeout);
      end
    end
  end

`ifdef FORMAL
  // Every proof that contains an engine also checks that the saved word is the table word of the current state.
  always @(posedge clk)
    if (rst_n) assert (cur == tbl[state*W +: W]);

  // The registered comparisons equal the comparisons with the settings of one clock ago (after the first clock).
  // (Left out with NO_PULSE_CHECK, so that the engine proof's mutants have to be caught by its model.)
`ifndef NO_PULSE_CHECK
  reg [7:0] f_long, f_timeout;
  reg       f_past = 1'b0;
  always @(posedge clk) begin f_long <= pulse_long; f_timeout <= pulse_timeout; f_past <= 1'b1; end
  always @(posedge clk)
    if (f_past) assert (long_pulse == (width >= f_long) && timed_out == (timer >= f_timeout));
`endif
`endif
endmodule
