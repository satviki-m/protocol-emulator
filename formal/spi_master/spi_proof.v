// Program-level proof: SPI master (programs/spi_master_mode0.sm; the other modes with -DCPOL or -DCPHA, see
// formal/spi_modes) on the real engine RTL against an
// independent spec monitor, for every byte sequence, every MISO behaviour and every tick pattern.
//
// Spec (tick time, k = ticks since the byte was taken; half period = 4 ticks):
//   CS_n is low for k in [0,72) and high otherwise; SCK idles at CPOL;
//   bit i (MSB first, i = 0..7) is on MOSI for k in [4+8i, 12+8i) and SCK is at its other level for the second half of
//   that time (CPHA 0) or the first half (CPHA 1);
//   so SCK pulses exactly 8 times and MOSI is stable across every sampling edge, which is always in the middle.
//   The byte handed to the host (rx_push, once, at k = 68) equals the 8 MISO values present at the sampling edges (the
//   leading edges with CPHA 0, the trailing ones with CPHA 1), first sample = MSB.
// The engine only takes a byte it was offered and never starts a frame inside a frame.
`default_nettype none
`include "table.vh"
module spi_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
`ifdef CPOL
  localparam POL = 1'b1;
`else
  localparam POL = 1'b0;
`endif
`ifdef CPHA
  localparam PHA = 1'b1;
`else
  localparam PHA = 1'b0;
`endif
  wire pop, rx_push, line, sck, cs_n;
  wire [7:0] rx_data, rx_o, sh;
  wire [ABITS-1:0] state;
  wire [3:0] c0;
  wire [4:0] dw;

  engine_slice #(.ABITS(ABITS)) dut (.pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF), .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n),
      .state(state), .c0(c0), .dwell_o(dw), .sh_o(sh), .rx_o(rx_o));

  // ---------- environment assumptions (the host FIFO) ----------
  reg first = 1'b1;
  reg pv = 1'b0, pp = 1'b0;
  reg [7:0] pd = 8'd0;
  always @(posedge clk) begin
    first <= 1'b0; pv <= tx_valid; pp <= pop; pd <= tx_data;
  end
  always @* begin
    if (first) assume (!rst_n);
    if (!first && rst_n && pv && !pp) assume (tx_valid && tx_data == pd);
  end

  // ---------- spec monitor (written from the SPI spec, not from the program) ----------
  reg        active = 1'b0;
  reg [6:0]  k = 7'd0;
  reg [7:0]  byte_q = 8'd0;
  always @(posedge clk) begin
    if (!rst_n) begin
      active <= 1'b0; k <= 7'd0;
    end else if (tick) begin
      if (pop) begin active <= 1'b1; k <= 7'd0; byte_q <= tx_data; end
      else if (active) begin
        if (k == 7'd75) active <= 1'b0; else k <= k + 1'b1;
      end
    end
  end

  // observe the pins: MISO is captured at every sampling edge of SCK (value just before the edge)
  reg sck_q = POL, miso_q = 1'b0;
  reg [7:0] rxm = 8'd0;
  wire sampling = sck != sck_q && sck == (POL ^ PHA ^ 1'b1);     // rising in modes 0 and 3, falling in 1 and 2
  always @(posedge clk) begin
    sck_q <= sck; miso_q <= miso;
    if (!rst_n) rxm <= 8'd0;
    else if (sampling) rxm <= {rxm[6:0], miso_q};
  end
  wire [7:0] rxm_eff = sampling ? {rxm[6:0], miso_q} : rxm;   // includes the edge seen this cycle

  wire [6:0] kb   = k - 7'd4;
  wire [2:0] bidx = kb[5:3];                                   // which bit (0 = MSB) for k in [4,68)
  wire       exp_mosi = byte_q[3'd7 - bidx];
  wire       exp_sck  = POL ^ (k >= 7'd4 && k < 7'd68 && (kb[2] ^ PHA));

  reg pushed = 1'b0;
  always @(posedge clk) begin
    if (!rst_n || pop) pushed <= 1'b0;
    else if (rx_push) pushed <= 1'b1;
  end

  always @* if (!first) begin
    if (active) begin
      assert (cs_n == (k >= 7'd72));
      assert (sck == exp_sck);
      if (k >= 7'd4 && k < 7'd68) assert (line == exp_mosi);
    end else begin
      assert (cs_n == 1'b1);
      assert (sck == POL);
    end
    if (pop)     assert (tx_valid);
    if (pop)     assert (!active);
    if (rx_push) assert (active && k == 7'd67 && tick);        // exactly at the end of the last high phase
    if (rx_push) assert (rx_data == rxm_eff);                   // the byte the slave actually sent
    if (rx_push) assert (!pushed);                              // once per frame
    if (active && k >= 7'd68) assert (pushed);                  // completeness: the received byte is always handed over
  end

  // Inductive-strengthening invariants: GENERATED from the compiled table (sw/compiler/invgen.py).
  `include "invariants.vh"
  // The frame length the program really has must equal the spec's (76 ticks).
  always @* assert (FRAME == 76);

`ifdef COVER
  // Non-vacuity: with ticks every cycle, byte 0xA5 offered and MISO tied high, a full frame completes with rx = 0xFF.
  always @* begin
    assume (tick); assume (tx_valid); assume (tx_data == 8'hA5); assume (miso);
    if (!first) assume (rst_n);
  end
  always @* if (!first) cover (rx_push && byte_q == 8'hA5 && rx_data == 8'hFF);
`endif
endmodule
