// Program-level proof: the acknowledging CAN receiver (programs/can_frame_rx_ack.sm) on the real engine RTL, for any
// input waveform, any tick pattern and every data length.
//
// Spec. Data bits are counted with the stuff bits removed, from the start of the frame. Since the reset:
//   (1) Bytes: a byte is delivered after data bit 8, after bit 16, after bit 19, and after every further 8 bits up to
//       19 + 8*LEN. LEN is 0 for a remote frame (bit 13, RTR, is 1), else the DLC (bits 16..19), but at most 8. Every
//       delivered data byte is the last 8 data bits received. No data bit is skipped or counted twice.
//   (2) Status: then the status byte is delivered, after exactly 15 CRC bits (bit 34 + 8*LEN), or earlier only if a
//       stuffing error was seen.
//   (3) Delimiter: the receiver takes the next data bit as the CRC delimiter (bit 35 + 8*LEN), and no other.
//   (4) ACK: `line` is low exactly from the 3rd tick to the 11th tick after the tick on which it took the delimiter
//       (8 ticks: one bit time), and only if no stuffing error was seen in the frame and the CRC was right (crc_ok).
//       Otherwise `line` is high. So every good frame is acknowledged once, and nothing else.
// The delimiter's own level is not checked (a dominant delimiter is a form error; the sender sees it as a bit error
// and sends an error frame anyway).
// On the scripted frames (SPEC_ONLY below: a tick every clock, a sender with 8-tick bits) this is also checked on the
// bus: `line` is low exactly in the ACK slot, delayed by one tick (from the bit after the delimiter).
// (That the bits are de-stuffed and CRC-checked correctly is proved for any program in formal/rx_engine.)
`default_nettype none
`include "table.vh"
module can_rx_ack_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso,
    input wire resync_en
);
  // state numbers, in the order the program lists them
  localparam IDLE = 0, HALF = 1, B1 = 2, P1 = 3, B2 = 4, P2 = 5, B3 = 6, P3 = 7, D = 8, DP = 9, CR = 10, C = 11, ST = 12,
             DL = 13, DW = 14, AW = 15, ACK = 16, ACKE = 17, QL = 18, QH = 19,
             BR = 20, DB = 21, L = 22, PL = 23, RB = 24, RP2 = 25, RC = 26, RP3 = 27;

  wire             rx_push, line;
  wire [7:0]       rx_data, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell_o;
  wire [22:0]      rx_state_o;
  (* keep *) wire  p_crc_ok;        // the engine's crc_ok condition (connected by run.sh)

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b1), .nrzi_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .resync_en(resync_en),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .c1(c1), .dwell_o(dwell_o),
      .rx_o(rx_o), .rx_state_o(rx_state_o));

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);                 // the first clock is in reset

  // ---- monitor ----
  reg f_executed = 1'b0;          // a state was entered at the previous clock edge (its block op ran)
  reg f_level;                    // the input level that op saw
  reg [3:0] f_run;                // the stuff run length before that op
  always @(posedge clk) begin
    f_executed <= rst_n && tick && dwell_o == 0;
    f_level    <= miso;
    f_run      <= rx_state_o[5:2];
  end
  wire serr = rx_state_o[22];     // a stuffing error since the start of the frame

  wire receives = (state == B1) || (state == B2) || (state == B3) || (state == D) || (state == C) || (state == DL)
                  || (state == DB) || (state == L) || (state == RB) || (state == RC);
  wire data     = f_executed && receives && !(f_run >= 4'd5);    // a data bit (not a stuff bit) arrived
  wire delim    = data && state == DL;                           // the bit taken as the CRC delimiter

  reg [7:0] r_n, r_byte;          // data bits so far in this frame; the last 8 of them
  reg [3:0] r_dlc;
  reg       r_rtr;
  wire [7:0] n    = (f_executed && state == IDLE) ? 8'd0 : r_n + {7'd0, data};
  wire [7:0] last = data ? {r_byte[6:0], f_level} : r_byte;
  wire       rtr  = (data && r_n == 8'd12) ? f_level : r_rtr;          // the 13th bit
  wire [3:0] dlc  = (data && r_n == 8'd18) ? last[3:0] : r_dlc;        // bits 16..19
  wire [3:0] len  = rtr ? 4'd0 : dlc[3] ? 4'd8 : dlc;

  // the ACK: ticks since the delimiter was taken, and whether the frame was good then
  reg       r_have, r_good;
  reg [3:0] r_k;
  wire       have = delim || (r_have && !(f_executed && state == IDLE));
  wire       good = delim ? (!serr && p_crc_ok) : r_good;
  wire [3:0] k    = delim ? 4'd0 : r_k;
  wire       ack_due = have && good && k >= 4'd3 && k <= 4'd10;

  always @(posedge clk)
    if (!rst_n) begin
      r_n <= 8'd0; r_byte <= 8'd0; r_dlc <= 4'd0; r_rtr <= 1'b0; r_have <= 1'b0; r_good <= 1'b0; r_k <= 4'd0;
    end else begin
      r_n <= n; r_byte <= last; r_dlc <= dlc; r_rtr <= rtr; r_have <= have; r_good <= good;
      r_k <= (tick && k != 4'd15) ? k + 4'd1 : k;
    end

  wire [7:0] end_of_data = 8'd19 + {1'b0, len, 3'b000};
  wire [7:0] end_of_crc  = end_of_data + 8'd15;
  wire pushes = (state == P1) || (state == P2) || (state == P3) || (state == DP) || (state == ST)
                || (state == PL) || (state == RP2) || (state == RP3);

  always @(posedge clk) if (!first) begin
    if ($past(rst_n)) begin
      // (1), (2): a byte is delivered exactly on entering the push states; a data byte holds the last 8 data bits
      assert ($past(rx_push) == (f_executed && pushes));
      if (f_executed && pushes && state != ST) assert ($past(rx_data) == last);
      if (f_executed && state == ST) assert (n == end_of_crc || serr);
      // (3)
      if (delim) assert (n == end_of_crc + 8'd1);
      // (4)
      assert (line == !ack_due);
    end else
      assert (line && !have);
  end

`ifndef SPEC_ONLY
  // ---- induction invariants: where in the frame each state is ----
  always @(posedge clk) if (!first) begin
    if ($past(rst_n)) begin
      assert (rx_o == last);
      assert (line == (state != ACK));
      assert (state <= RP3);
      if (!(state == DL || state == AW || state == ACK || state == ACKE || state == QL || state == QH)) assert (!have);
      case (state)
        IDLE: assert (n == 0);
        HALF: assert (n == 0 && c0 == 8);
        B1:   assert (c0 <= 8 && n + c0 == 8);
        P1:   assert (n == 8 && c0 == 5);
        B2:   assert (c0 <= 5 && n + c0 == 13 && (c0 != 0 || rtr == rx_o[0]));
        BR:   assert (n == 13 && c0 == 3 && rtr == rx_o[0]);
        DB:   assert (c0 <= 3 && n + c0 == 16 && !rtr);
        P2:   assert (n == 16 && c0 == 3 && !rtr);
        // DLC[3] (bit 16) is n - 16 places up in the shift register
        B3:   assert (c0 <= 3 && n + c0 == 19 && !rtr && !rx_o[2'd3 - c0[1:0]] && (c0 != 0 || dlc == rx_o[3:0]));
        L:    assert (c0 <= 3 && n + c0 == 19 && !rtr && rx_o[2'd3 - c0[1:0]] && (c0 != 0 || (dlc[3] && dlc == rx_o[3:0])));
        P3:   assert (n == 19 && c0 == 8 && !rtr && !dlc[3] && c1 == len);
        PL:   assert (n == 19 && c0 == 8 && !rtr && dlc[3] && c1 == len);
        RB:   assert (c0 <= 3 && n + c0 == 16 && rtr);
        RP2:  assert (n == 16 && c0 == 3 && rtr);
        RC:   assert (c0 <= 3 && n + c0 == 19 && rtr);
        RP3:  assert (n == 19 && rtr);
        D:    assert (c0 <= 8 && c1 >= 1 && c1 <= len && n + c0 + {1'b0, c1 - 4'd1, 3'b000} == end_of_data);
        DP:   assert (c0 == 8 && c1 < len && n + {1'b0, c1, 3'b000} == end_of_data);
        CR:   assert (n == end_of_data && c0 == 15);
        C:    assert (c0 <= 15 && n + c0 == end_of_crc);
        ST:   assert (c0 == 1 && n <= end_of_crc && (n == end_of_crc || serr));
        DL:   assert (c0 <= 1 && dwell_o == 0 && (c0 == 1 ? (n == end_of_crc && !have)
                      : (n == end_of_crc + 8'd1 && have && k == 0 && good == (!serr && p_crc_ok))));
        DW:   assert (c0 == 1 && n == end_of_crc);
        AW:   assert (c0 == 0 && n == end_of_crc + 8'd1 && have && dwell_o <= 1 && k + dwell_o == 2
                      && good == (!serr && p_crc_ok));
        ACK:  assert (have && good && dwell_o <= 7 && k + dwell_o == 10);
        ACKE: assert (have && good && dwell_o == 0 && k == 11);
        QL:   assert (!have || !good || k >= 11);
        QH:   assert (!have || !good || k >= 11);
        default: ;
      endcase
    end else
      assert (state == IDLE && n == 0 && rx_o == 0 && last == 0);
  end
`endif

`ifdef SPEC_ONLY
  // For the mutants and the cover: a tick every clock, resync on, and one frame from formal/can_rx_ack/frames.py with
  // bits of 8 ticks from clock T0, then a recessive bus. Default GOOD; -DF_PLAIN, -DF_BADCRC, -DF_STUFFEND pick another.
  `include "frames.vh"
`ifdef F_PLAIN
  localparam integer N = PLAIN_N;    localparam [63:0] WAVE = PLAIN;    localparam ACKED = 1;
`elsif F_BADCRC
  localparam integer N = BADCRC_N;   localparam [63:0] WAVE = BADCRC;   localparam ACKED = 0;
`elsif F_STUFFEND
  localparam integer N = STUFFEND_N; localparam [63:0] WAVE = STUFFEND; localparam ACKED = 0;
`else
  localparam integer N = GOOD_N;     localparam [63:0] WAVE = GOOD;     localparam ACKED = 1;
`endif
  localparam integer T0 = 16;
  localparam integer SLOT = T0 + 8 * (N + 1) + 1;                     // the ACK slot as the receiver drives it
  reg [9:0] cyc = 10'd0;
  always @(posedge clk) cyc <= cyc + 10'd1;
  wire [9:0] at = cyc - T0;
  wire       wave = (cyc >= T0 && at[9:3] < N) ? WAVE[at[9:3]] : 1'b1;
  always @* begin
    assume (tick && resync_en && miso == wave);
    if (!first) assume (rst_n);
    // on the bus: low exactly for the 8 ticks of the ACK slot, and only for a good frame
    assert (line == !(ACKED && cyc >= SLOT && cyc < SLOT + 8));
  end
`endif

`ifdef COVER
  reg [2:0] got = 3'd0;
  reg [7:0] status = 8'd0;
  always @(posedge clk) if (rx_push) begin
    if (got != 3'd7) got <= got + 3'd1;
    status <= rx_data;
  end
  // two header bytes, the byte with the DLC (0), the status (CRC good, no stuff error), and the ACK over
  always @* if (!first) cover (cyc == SLOT + 16 && got == 3'd4 && status == 8'h01);
`endif
endmodule
