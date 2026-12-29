// Program-level proof: the CAN transmitter (programs/can_frame_tx.sm) on the real engine RTL, for any host bytes, any
// bus waveform (so any arbitration loss or missing ACK), any tick pattern and every data length.
//
// Spec, for every bit the engine puts on the wire after taking the length byte L and the first frame byte:
//   * data bits are the host's bytes, MSB first, in order: 19 header bits, then 8*L data bits (L = low 4 bits);
//   * then exactly 15 bits of the CRC-15 of those data bits, MSB first;
//   * a stuff bit (the opposite of the previous bit) is sent exactly when 5 equal bits have just gone out;
//   * arbitration and stuff bits in it are read back from the bus, and the engine gives up only if the bus differs;
//   * the line is recessive from the CRC delimiter on;
//   * a frame starts only when the bus has been recessive for 11 bit times (88 ticks);
//   * it marks the length byte in the transmit queue, and goes back to it exactly when it lost arbitration;
//   * the result byte is 0 (acknowledged), 1 (no ACK) or 2 (lost arbitration), matching what happened.
`default_nettype none
`include "table.vh"
module can_tx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso,
    output wire       mon_pop,      // the mon_* outputs are for can_tx_cover.v
    output wire       mon_rewind,
    output wire       mon_push,
    output wire [7:0] mon_data,
    output wire       mon_line,
    output wire [4:0] mon_state
);
  // state numbers, in the order the program lists them
  localparam IDLE = 0, LEN = 1, BUSY = 2, QUIET = 3, PULL = 4, A_S = 5, A_M = 6, A_ML = 7, A_ST = 8, A_STM = 9, H_S1 = 10, H_S = 11, H_ST = 12,
             HL = 13, HL_ST = 14, D1 = 15, D_S = 16, D_ST = 17, D_L = 18, DL_ST = 19, C1 = 20, C = 21, C_ST = 22,
             DELIM = 23, ACK_S = 24, ACK_M = 25, ACKD = 26, EOF = 27, R1 = 28, R2 = 29, RP = 30;

  wire             pop, keep, rewind, rx_push, line;
  wire [7:0]       rx_data, rx_o, sh_o;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell_o;
  wire [24:0]      tx_state_o;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'd88), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b1), .nrzi_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .resync_en(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pop(pop), .keep(keep), .rewind(rewind), .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .c1(c1), .dwell_o(dwell_o),
      .sh_o(sh_o), .rx_o(rx_o), .tx_state_o(tx_state_o));

  assign mon_pop = pop;
  assign mon_rewind = rewind;
  assign mon_push = rx_push;
  assign mon_data = rx_data;
  assign mon_line = line;
  assign mon_state = state;

  // ---- monitor ----
  reg f_past = 1'b0;
  reg f_entered = 1'b0;           // a state was entered at the previous clock edge (its actions ran)
  reg f_pop, f_keep, f_rewind;
  reg [7:0] f_byte;               // what the host offered at that edge
  always @(posedge clk) begin
    f_past    <= 1'b1;
    f_entered <= rst_n && tick && dwell_o == 0;
    f_pop     <= pop;
    f_keep    <= keep;
    f_rewind  <= rewind;
    f_byte    <= tx_data;
  end
  wire in = f_entered;

  // ticks that the bus has been recessive for, before this clock and with it (and up to 255)
  (* keep *) wire [7:0] p_timer;                           // connected in the script: induction needs to see inside
  (* keep *) wire       p_miso_q;
  reg [7:0] r_quiet = 8'd0, f_quiet = 8'd0;
  always @(posedge clk) begin
    r_quiet <= (!rst_n || !miso) ? 8'd0 : (tick && r_quiet != 8'hFF) ? r_quiet + 8'd1 : r_quiet;
    f_quiet <= r_quiet;
  end

  wire sends_data  = (state == A_S) || (state == H_S1) || (state == H_S) || (state == HL) || (state == D1) ||
                     (state == D_S) || (state == D_L);
  wire sends_stuff = (state == A_ST) || (state == H_ST) || (state == HL_ST) || (state == D_ST) || (state == DL_ST) ||
                     (state == C_ST);
  wire sends_crc   = (state == C1) || (state == C);
  wire pulls       = (state == LEN) || (state == PULL);
  wire sends       = sends_data || sends_stuff || sends_crc;

  reg [7:0]  r_sh;    reg [3:0] r_cnt;                     // the host byte being sent and how many of its bits are left
  reg [3:0]  r_run;   reg       r_last;                    // run of equal bits on the wire
  reg [14:0] r_crc;                                        // CRC-15 of the data bits; shifts out in the CRC field
  reg [7:0]  r_n;     reg [3:0] r_k;                       // data bits / CRC bits sent in this frame
  reg [3:0]  r_len;                                        // L
  reg        r_lost, r_noack;

  wire       refill    = in && sends_data && r_cnt == 4'd0;
  wire       data_bit  = refill ? f_byte[7] : r_sh[7];
  wire       wire_bit  = sends_stuff ? !r_last : sends_crc ? r_crc[14] : data_bit;
  wire [7:0] m_sh      = (in && pulls) ? f_byte : refill ? {f_byte[6:0], 1'b0} : (in && sends_data) ? {r_sh[6:0], 1'b0} : r_sh;
  wire [3:0] m_cnt     = (in && pulls) ? 4'd8 : refill ? 4'd7 : (in && sends_data) ? r_cnt - 4'd1 : r_cnt;
  wire [3:0] m_run     = (in && pulls) ? 4'd0 : !(in && sends) ? r_run : (wire_bit == r_last ? r_run + 4'd1 : 4'd1);
  wire       m_last    = (in && pulls) ? 1'b0 : (in && sends) ? wire_bit : r_last;
  wire [14:0] m_crc    = (in && pulls) ? 15'd0 :
                         (in && sends_data) ? ({r_crc[13:0], 1'b0} ^ ((r_crc[14] ^ data_bit) ? 15'h4599 : 15'd0)) :
                         (in && sends_crc) ? {r_crc[13:0], 1'b0} : r_crc;
  wire [7:0] n         = (in && state == PULL) ? 8'd0 : r_n + {7'd0, in && sends_data};
  wire [3:0] k         = (in && state == PULL) ? 4'd0 : r_k + {3'd0, in && sends_crc};
  wire [3:0] len       = (in && state == LEN) ? f_byte[3:0] : r_len;
  wire       lost      = (in && state == PULL) ? 1'b0 : (in && state == R2) ? 1'b1 : r_lost;
  wire       noack     = (in && state == PULL) ? 1'b0 : (in && state == R1) ? 1'b1 : r_noack;

  always @(posedge clk)
    if (!rst_n) begin
      r_sh <= 0; r_cnt <= 0; r_run <= 0; r_last <= 0; r_crc <= 0; r_n <= 0; r_k <= 0; r_len <= 0; r_lost <= 0; r_noack <= 0;
    end else begin
      r_sh <= m_sh; r_cnt <= m_cnt; r_run <= m_run; r_last <= m_last; r_crc <= m_crc; r_n <= n; r_k <= k; r_len <= len;
      r_lost <= lost; r_noack <= noack;
    end

  wire [7:0] end_of_data = 8'd19 + {1'b0, len, 3'b000};

  initial assume (!rst_n);
  always @(posedge clk) begin
    if (f_past && $past(rst_n)) begin
      // engine and monitor agree on the transmit state
      assert (sh_o == m_sh);
      assert (tx_state_o == {m_cnt, 1'b0, m_crc, m_run, m_last});
      // bytes are taken from the host only by `pull` and by a data bit that needs the next byte
      assert (f_pop == (in && (pulls || refill)));
      assert (f_keep == (in && state == LEN));
      assert (f_rewind == (in && state == R2));

      // the frame starts on a quiet bus
      assert (!p_miso_q || r_quiet >= p_timer);
      if (state == QUIET) assert (dwell_o == 5'd0 && (p_miso_q || p_timer == 8'd0));
      if (in && state == PULL) assert (f_quiet >= 8'd88);

      // what goes on the wire
      if (in && sends)       assert (line == wire_bit);
      if (in && sends)       assert (sends_stuff == (r_run >= 4'd5));        // stuff bits exactly when due
      if (in && sends_stuff) assert (line != $past(line));
      assert (r_run <= 4'd5 && m_run <= 4'd5);
      if (sends_stuff || state == A_STM) assert (m_run == 4'd1);           // right after a stuff bit no other can be due
      if (pulls) assert (m_run == 4'd0 && !m_last);                          // a `pull` restarts the stuffer
      // between a bit and the next, the line keeps it
      if (state >= A_S && state <= C_ST) assert (line == m_last);
      // recessive from the CRC delimiter on, and when giving up
      if (state == IDLE || state == DELIM || state == ACK_S || state == ACK_M || state == ACKD || state == EOF ||
          state == R1 || state == R2 || state == RP || state == LEN || state == BUSY || state == QUIET) assert (line);

      // arbitration: we carry on only while the bus shows what we sent, and give up only when it does not
      if (in && ((state == A_S && n > 8'd1) || state == H_S1 || state == A_ST)) assert (rx_o[0] == r_last);
      if (in && state == R2)  assert (rx_o[0] != r_last);
      if (in && state == R1)  assert (rx_o[0]);
      if (in && state == ACKD) assert (!rx_o[0]);

      // one result byte per frame, and it says what happened
      assert ($past(rx_push) == (in && state == RP));
      if (in && state == RP) assert ($past(rx_data) == (lost ? 8'd2 : noack ? 8'd1 : 8'd0));

      // where in the frame each state is
      assert (state <= RP);
      case (state)
        LEN:       assert (m_sh[3:0] == len);
        BUSY:      assert (m_sh[3:0] == len);
        QUIET:     assert (m_sh[3:0] == len);
        PULL:      assert (n == 0 && k == 0 && c0 == 13 && c1 == len && !lost && !noack);
        A_S:       assert (c0 <= 12 && n + c0 == 13 && c1 == len && k == 0 && !lost && !noack);
        A_M:       assert (c0 >= 1 && c0 <= 12 && n + c0 == 13 && c1 == len && k == 0 && !lost && !noack);
        A_ML:      assert (c0 == 0 && n == 13 && c1 == len && k == 0 && !lost && !noack);
        A_ST: assert (c0 <= 12 && n + c0 == 13 && c1 == len && k == 0 && !lost && !noack);
        A_STM: assert (c0 <= 12 && n + c0 == 13 && c1 == len && k == 0 && !lost && !noack);
        H_S1:      assert (n == 14 && c0 == 4 && c1 == len && k == 0 && !lost && !noack);
        H_S: assert (c0 <= 4 && n + c0 == 18 && c1 == len && k == 0 && !lost && !noack);
        H_ST: assert (c0 <= 4 && n + c0 == 18 && c1 == len && k == 0 && !lost && !noack);
        HL: assert (n == 19 && c1 == len && k == 0 && !lost && !noack);
        HL_ST: assert (n == 19 && c1 == len && k == 0 && !lost && !noack);
        D1: assert (c0 == 6 && c1 >= 1 && c1 <= len && n + c0 + 1 + {1'b0, c1 - 4'd1, 3'b000} == end_of_data &&
                           k == 0 && !lost && !noack);
        D_S: assert (c0 <= 5 && c1 >= 1 && c1 <= len && n + c0 + 1 + {1'b0, c1 - 4'd1, 3'b000} == end_of_data &&
                           k == 0 && !lost && !noack);
        D_ST: assert (c0 <= 6 && c1 >= 1 && c1 <= len && n + c0 + 1 + {1'b0, c1 - 4'd1, 3'b000} == end_of_data &&
                           k == 0 && !lost && !noack);
        D_L: assert (c1 < len && n + {1'b0, c1, 3'b000} == end_of_data && k == 0 && !lost && !noack);
        DL_ST: assert (c1 < len && n + {1'b0, c1, 3'b000} == end_of_data && k == 0 && !lost && !noack);
        C1:        assert (n == end_of_data && k == 1 && c0 == 14 && !lost && !noack);
        C: assert (n == end_of_data && c0 <= 14 && k + c0 == 15 && !lost && !noack);
        C_ST: assert (n == end_of_data && c0 <= 14 && k + c0 == 15 && !lost && !noack);
        DELIM: assert (n == end_of_data && k == 15 && !lost && !noack);
        ACK_S: assert (n == end_of_data && k == 15 && !lost && !noack);
        ACK_M: assert (n == end_of_data && k == 15 && !lost && !noack);
        ACKD:      assert (n == end_of_data && k == 15 && c0 == 10 && !lost && !noack);
        EOF:       assert (n == end_of_data && k == 15 && c0 <= 10 && !lost && !noack);
        R1:        assert (n == end_of_data && k == 15 && c0 == 1 && noack && !lost);
        R2:        assert (c0 == 2 && lost && !noack && k == 0 && n <= 13);
        RP:        assert (c0 == (lost ? 4'd2 : noack ? 4'd1 : 4'd0));
        default: ;
      endcase
    end
    if (f_past && !$past(rst_n)) assert (state == IDLE && line && tx_state_o == 0 && sh_o == 0);
  end
endmodule
