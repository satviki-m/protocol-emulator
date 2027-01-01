// Program-level proof: the I2C target (programs/i2c_target.sm) on the real engine RTL, for any address setting
// (MATCH, MASK), any tick pattern and any bytes.
//
// The bus: SDA = the master's SDA AND the engine's `line` (open drain); the engine reads that as input 1 and SCL as
// input 2. Everything is counted in ticks, on the wires as the ticks see them.
//
// While the master behaves (below), since the reset:
//   (1) the engine pulls SDA low only from the fall of SCL after the 8th bit of a byte to the fall after the 9th, and
//       only when that byte is an address byte that matches (((byte ^ MATCH) & MASK) == 0) with R/W = 0 (write), or a
//       data byte of a transfer that began with one;
//   (2) in those ACK clocks SDA is low on the tick on which SCL rises and on the tick before, and while SCL is high;
//   (3) every data byte of such a transfer is pushed to the host once, after its 8th bit and before the 9th clock rises,
//       with the first bit in bit 7; nothing else is pushed;
//   (4) between transfers (after a STOP, after the reset, or when the address did not match) it waits for a START.
//
// The master behaves when, in ticks:
//   - each SCL level lasts at least 4 ticks;
//   - its SDA is the same on the tick SCL rises and the two ticks before;
//   - its SDA changes while SCL is high only as a START or STOP, and not inside an address byte, between a START and the
//     next fall of SCL, or in the 9th clock (the program's documented limits);
//   - SCL does not fall on the tick right after a START, and SDA was high on the three ticks before a START (so the
//     bus is free for 3 ticks between a STOP and a START).
// The master's SDA is free otherwise (it should be released in the ACK clocks, but nothing depends on it).
`default_nettype none
`include "table.vh"
module i2c_target_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       msda,          // the master's SDA (1 = released)
    input wire       scl
);
  localparam IDLE = 0, IH = 1, SF = 2, S0 = 3, AL = 4, AS = 5, AW = 6, AD = 7, AM = 8, ACK = 9, AK2 = 10, REL = 11,
             DL = 12, DS = 13, DH1 = 14, DH0 = 15, DF = 16, DP = 17;
  localparam L = 3'd4;              // shortest SCL level, in ticks

  (* anyconst *) wire [7:0] match, mask;

  wire             rx_push, line;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire             sda = msda && line;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(sda), .miso2(scl),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(match), .match_mask(mask),
      .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .rx_o(rx), .dwell_o(dwell));

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);                 // the first clock is in reset

  // ---------- what the ticks saw ----------
  reg       seen = 1'b0;            // a tick since the reset
  reg       pS = 1'b1, pC = 1'b1;   // bus SDA and SCL on the last tick
  reg       pM = 1'b1, pM2 = 1'b1;  // the master's SDA on the last tick and the one before
  reg       pS2 = 1'b1, pS3 = 1'b1; // bus SDA on the tick before the last, and the one before that
  reg       pL = 1'b1;              // the engine's `line` on the last tick
  reg [2:0] lvl = 3'd7;             // ticks SCL has had its level (stops at 7)
  // ---------- the transfer ----------
  reg       xfer = 1'b0;            // inside a transfer (from a START to a STOP)
  reg       byte0 = 1'b0;           // the byte in progress is the address byte
  reg [3:0] bitn = 4'd0;            // rising edges of SCL in this byte, 0..9
  reg [7:0] bits = 8'd0;            // bus SDA at those edges, newest in bit 0
  reg       hiS = 1'b0;             // a START, and SCL has not fallen since
  reg       justS = 1'b0;           // the last tick was a START
  reg       justP = 1'b0;           // the last tick was a STOP
  reg       ours = 1'b0;            // the address matched a write: this transfer is for the engine
  reg       ack = 1'b0;             // the engine must acknowledge the byte in progress
  reg       pend = 1'b0;            // a data byte is complete and not yet pushed
  reg       healthy = 1'b1;

  wire rise   = seen && !pC && scl;
  wire fall   = seen && pC && !scl;
  wire startE = seen && pC && scl && pS && !sda;
  wire stopE  = seen && pC && scl && !pS && sda;
  wire mchange_high = seen && pC && scl && msda != pM;
  wire in_addr = xfer && byte0 && bitn >= 1 && bitn <= 8;
  wire [7:0] byte_now = {bits[6:0], sda};
  wire addr_hit = (((byte_now ^ match) & mask) == 8'd0) && !sda;

  wire bad = tick && seen && (
      ((rise || fall) && lvl < L)                                      // a level too short
   || (rise && !(msda == pM && pM == pM2))                             // SDA moves too close to a rising edge
   || (mchange_high && (in_addr || hiS || (xfer && bitn == 4'd9) || !(startE || stopE)))   // only START, STOP; not there
   || (fall && justS)                                                  // SCL falls right after a START
   || (startE && !(pS2 && pS3)));                                      // SDA high too briefly before a START
  wire good_now = healthy && !bad;

  always @(posedge clk)
    if (!rst_n) begin
      seen <= 1'b0; xfer <= 1'b0; byte0 <= 1'b0; bitn <= 4'd0; hiS <= 1'b0; justS <= 1'b0; justP <= 1'b0;
      ours <= 1'b0; ack <= 1'b0; pend <= 1'b0; healthy <= 1'b1;
    end else begin
      healthy <= good_now;
      if (rx_push) pend <= 1'b0;
      if (tick) begin
        seen <= 1'b1;
        pS <= sda; pS2 <= pS; pS3 <= pS2; pC <= scl; pM <= msda; pM2 <= pM; pL <= line;
        lvl <= (seen && scl != pC) ? 3'd1 : (lvl != 3'd7 ? lvl + 3'd1 : lvl);
        justS <= startE;
        justP <= stopE;
        if (startE) begin
          xfer <= 1'b1; byte0 <= 1'b1; bitn <= 4'd0; hiS <= 1'b1; ours <= 1'b0; ack <= 1'b0; pend <= 1'b0;
        end else if (stopE) begin                                   // (a byte cut short by START or STOP is dropped)
          xfer <= 1'b0; ours <= 1'b0; ack <= 1'b0; bitn <= 4'd0; pend <= 1'b0;
        end else begin
          if (fall) begin
            hiS <= 1'b0;
            if (bitn == 4'd9) begin bitn <= 4'd0; byte0 <= 1'b0; ack <= 1'b0; end
          end
          if (rise && xfer) begin
            bits <= byte_now;
            bitn <= bitn + 4'd1;
            if (bitn == 4'd7) begin
              if (byte0) begin ours <= addr_hit; ack <= addr_hit; end
              else begin ack <= ours; pend <= ours; end
            end
          end
        end
      end
    end

  wire [7:0] got_mask = (8'd1 << bitn[2:0]) - 8'd1;   // the bits received in this byte so far (bitn 0..7)
  wire       rx_ok = bitn >= 4'd8 ? rx == bits : ((rx ^ bits) & got_mask) == 8'd0;
  wire       quiet = !ack && !pend && (!xfer || !ours) && !(xfer && byte0 && (bitn < 8 || (bitn == 8 && pC)));

  always @* if (!first && rst_n && good_now && seen) begin
    // (1) SDA pulled only in the ACK clock of a byte to acknowledge
    if (!line) assert (ack && (bitn == 4'd9 || (bitn == 4'd8 && !pC)));
    // (2) low on the rising edge of the 9th clock and the tick before, and while SCL is high
    if (tick && rise && bitn == 4'd8 && ack) assert (!line && !pS);
    if (ack && bitn == 4'd9) assert (!line);
    // (3) the data bytes
    if (rx_push) assert (pend && tick && rx_data == bits);
    if (tick && rise && bitn == 4'd8) assert (!pend);
    // (4) waiting for a START between transfers
    if (!xfer) assert (state == IDLE || state == IH || state == SF || (justP && state == DH0));
  end

`ifndef SPEC_ONLY
  // ---------- where each state is in the transfer (for the induction) ----------
  always @* if (!first && rst_n && healthy) begin
    assert (dwell == 0);
    // the monitor's own consistency
    assert (bitn <= 4'd9);
    if (seen) assert (pS == (pM && pL) && lvl != 0);                   // open drain
    if (seen && state != ACK && state != AK2 && state != REL) assert (pL);
    if (seen && (state == AK2 || state == REL)) assert (!pL);
    if (seen && state == ACK) assert (lvl <= 3 || !pL);
    // how long SCL has had its level in the states that follow an edge
    if (seen && (state == AS || state == DS || state == AM || state == REL || state == DF)) assert (lvl == 1);
    if (seen && (state == AW || state == AD)) assert (lvl >= 2);
    if (seen && (state == DH1 || state == DH0)) assert ((justS || justP) ? lvl == 2 : lvl >= 2);
    if (!seen) assert (!xfer && !byte0 && bitn == 0 && !justS && !justP);   // as the reset left it
    if (bitn == 4'd9) assert (pC);                                     // its fall ends the byte
    if (xfer && byte0 && bitn == 0 && !hiS) assert (!pC);             // SCL has fallen since the START
    if (!xfer) assert (!ours && !ack && !pend && bitn == 0 && !hiS && !justS);
    if (hiS) assert (xfer && byte0 && bitn == 0 && pC);
    if (justS) assert (hiS && !pS);
    if (justP) assert (!xfer && pC && pS && !pS2);
    if (byte0 && bitn <= 7) assert (!ours && !ack);
    if (ack) assert (xfer && ours && bitn >= 8);
    if (xfer && ours && bitn >= 8) assert (ack);
    if (pend) assert (ack && !byte0 && bitn == 8);
    if (seen) case (state)
      IDLE:  assert (quiet && line && (!pS || !pC || justP || !pS3));  // it moves to IH on a tick with SDA high
      IH:    assert (quiet && line && pS);
      SF:    assert (line && !pS && pS2 && pM2 && !pM && (justS || !pC) && (justS ? (xfer && byte0 && bitn == 0 && hiS && !ours && !ack && !pend && pC) : quiet));
      S0:    assert (line && xfer && byte0 && bitn == 0 && hiS && pC && c0 == 8 && !ours && !ack && !pend);
      AL:    assert (line && xfer && byte0 && !pC && bitn <= 7 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && !hiS && !ours && !ack && !pend && rx_ok);
      AS:    assert (line && xfer && byte0 && pC && bitn >= 1 && bitn <= 8 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && !pend && rx_ok && rx[0] == pS
                     && (bitn == 8 ? (ack == ours && ours == ((((rx ^ match) & mask) == 8'd0) && !rx[0])) : (!ours && !ack)));
      AW:    assert (line && xfer && byte0 && pC && bitn >= 1 && bitn <= 7 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && !ours && !ack && !pend && rx_ok);
      AD:    assert (line && xfer && byte0 && pC && bitn == 8 && c0 == 0 && ack == ours && !pend && rx_ok
                     && ours == ((((rx ^ match) & mask) == 8'd0) && !rx[0]));
      AM:    assert (line && xfer && byte0 && !pC && bitn == 8 && ack == ours && !pend && rx_ok && lvl == 1
                     && ours == ((((rx ^ match) & mask) == 8'd0) && !rx[0]));
      ACK:   assert (!line && xfer && ours && ack && bitn == 8 && !pC && !pend && lvl >= 2 && (lvl <= 3 || !pS));
      AK2:   assert (!line && xfer && ours && ack && bitn == 9 && pC && !pend);
      REL:   assert (line && xfer && ours && !byte0 && !ack && bitn == 0 && !pC && c0 == 8 && !pend && lvl == 1);
      DL:    assert (line && xfer && ours && !byte0 && !ack && bitn <= 7 && !pC && {1'b0, c0} == 5'd8 - {1'b0, bitn} && !pend && rx_ok);
      DS:    assert (line && xfer && ours && !byte0 && pC && bitn >= 1 && bitn <= 8 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && rx_ok && rx[0] == pS
                     && ack == (bitn == 8) && pend == (bitn == 8));
      DH1:   assert (line && rx[0] && (justS ? (xfer && byte0 && bitn == 0 && hiS && !ours && !ack && !pend && pC && !pS)
                     : (xfer && ours && !byte0 && pC && pS && bitn >= 1 && bitn <= 8 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && rx_ok
                        && ack == (bitn == 8) && pend == (bitn == 8))));
      DH0:   assert (line && !rx[0] && (justP ? (!xfer && !ack && !pend && pC && pS)
                     : (xfer && ours && !byte0 && pC && !pS && bitn >= 1 && bitn <= 8 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && rx_ok
                        && ack == (bitn == 8) && pend == (bitn == 8))));
      DF:    assert (line && xfer && ours && !byte0 && !pC && bitn >= 1 && bitn <= 8 && {1'b0, c0} == 5'd8 - {1'b0, bitn} && rx_ok
                     && ack == (bitn == 8) && pend == (bitn == 8) && lvl == 1);
      DP:    assert (line && xfer && ours && !byte0 && !pC && bitn == 8 && c0 == 0 && ack && !pend && lvl == 2);
      default: assert (0);
    endcase
    else assert (state == IDLE && line);
  end
`endif

`ifdef SPEC_ONLY
  // For the mutants and the cover: a tick every clock, SCL 4 ticks low and 4 high, MATCH 0x84 (address 0x42), MASK 0xFE.
  // Slots of 8 ticks (SCL low on ticks 0..3, high on 4..7; the master's SDA changes on tick 1):
  //   0 idle, 1 START, 2..10 0x84 (write to 0x42) + ACK clock, 11..19 0x5A + ACK, 20..28 0xC3 + ACK, 29 STOP, 30 idle,
  //   31 START, 32..40 0x85 (a read of 0x42: no ACK), 41 STOP, 42 idle,
  //   43 START, 44..52 0x90 (a write to 0x48: not this target), 53..61 0x77, 62 STOP, 63.. idle
  always @* assume (match == 8'h84 && mask == 8'hFE);
  reg [9:0] cyc = 10'd0;
  reg       prev_m = 1'b1;
  always @(posedge clk) cyc <= cyc + 10'd1;
  wire [6:0] slot = cyc[9:3];
  wire [2:0] ph = cyc[2:0];
  function [7:0] byte_of(input [6:0] s);
    byte_of = s < 11 ? 8'h84 : s < 20 ? 8'h5A : s < 29 ? 8'hC3 : s < 41 ? 8'h85 : s < 53 ? 8'h90 : 8'h77;
  endfunction
  function [6:0] base_of(input [6:0] s);
    base_of = s < 11 ? 7'd2 : s < 20 ? 7'd11 : s < 29 ? 7'd20 : s < 41 ? 7'd32 : s < 53 ? 7'd44 : 7'd53;
  endfunction
  wire       in_byte    = (slot >= 2 && slot <= 28) || (slot >= 32 && slot <= 40) || (slot >= 44 && slot <= 61);
  wire       start_slot = slot == 1 || slot == 31 || slot == 43;
  wire       stop_slot  = slot == 29 || slot == 41 || slot == 62;
  wire [3:0] k = slot - base_of(slot);                  // 0..7 data bits, 8 the ACK clock
  wire       data_bit = byte_of(slot) >> (3'd7 - k[2:0]);
  wire       scl_w  = (in_byte || stop_slot) ? (ph >= 4) : 1'b1;          // idle and START slots keep SCL high
  wire       msda_w = start_slot ? (ph < 4) :                               // START: SDA falls with SCL high
                      stop_slot  ? (ph == 0 ? prev_m : ph >= 6) :           // STOP: SDA low, then rises with SCL high
                      in_byte    ? (ph == 0 ? prev_m : (k == 8 ? 1'b1 : data_bit)) :
                      1'b1;                                                 // idle
  always @(posedge clk) prev_m <= msda_w;
  always @* begin
    assume (tick && msda == msda_w && scl == scl_w);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  reg [1:0] pushes = 2'd0;
  always @(posedge clk) if (rx_push && pushes != 2'd3) pushes <= pushes + 2'd1;
  always @* if (!first) begin
    cover (healthy && pushes == 2'd2 && slot == 7'd64);   // the two data bytes, nothing for the read or the other target
  end
`endif
endmodule
