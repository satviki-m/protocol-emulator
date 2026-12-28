// Program-level proof: I2C master, one-byte write + STOP (programs/i2c_master_write1.sm) on the real engine RTL,
// against an independent pin-level spec monitor, for every byte, every target behaviour (ACK / NACK, any timing inside
// the ACK slot) and every tick pattern. The control flow depends on data: the ACK bit read from SDA picks the path.
//
// Spec (tick time, k = ticks since the byte was taken; half period = 4 ticks; SDA/SCL open drain):
//   k 0..3   START: SCL high, master pulls SDA low
//   k 4..67  8 data bits, MSB first: bit i on SDA for k in [4+8i, 12+8i); SCL high for k in [8+8i, 12+8i)
//   k 68..75 9th clock: master releases SDA; SCL low for 4 ticks then high for 4 ticks. The target may pull SDA low.
//            The sample at the rising edge is the ACK bit (0 = ACK, 1 = NACK).
//   ACK  : SCL low 76..83, high 84..91; SDA low 76..87, released 88..91 (STOP: SDA rises while SCL high). Frame = 92 ticks
//   NACK : SCL low 76..79, high 80..87; SDA low 76..83, released 84..87. Frame = 88 ticks
//   The byte handed to the host (once, at k = 76) equals the last 8 bits sampled at SCL rising edges; bit 0 = ACK bit.
//   Bus idle: SCL and SDA both released (high).
// Environment: the target only pulls SDA low inside the ACK slot (k in [68,76)); no clock stretching.
`default_nettype none
`include "table.vh"
module i2c_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       slv_sda        // target's SDA drive: 1 = released, 0 = pulling low
);
  wire pop, rx_push, line, sck, cs_n;
  wire [7:0] rx_data, rx_o, sh;
  wire [ABITS-1:0] state;
  wire [3:0] c0;
  wire [4:0] dw;
  wire sda = line & slv_sda;                      // wired-AND bus

  engine_slice #(.ABITS(ABITS)) dut (.pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF), .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .tx_valid(tx_valid), .tx_data(tx_data), .miso(sda), .miso2(1'b1),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n),
      .state(state), .c0(c0), .dwell_o(dw), .sh_o(sh), .rx_o(rx_o));

  // ---------- host FIFO assumptions ----------
  reg first = 1'b1;
  reg pv = 1'b0, pp = 1'b0;
  reg [7:0] pd = 8'd0;
  always @(posedge clk) begin first <= 1'b0; pv <= tx_valid; pp <= pop; pd <= tx_data; end

  // ---------- spec monitor (written from the I2C spec, not from the program) ----------
  reg        active = 1'b0;
  reg [6:0]  k = 7'd0;
  reg [7:0]  byte_q = 8'd0;
  reg        sck_q = 1'b0, sda_q = 1'b0;
  reg [3:0]  nrise = 4'd0;                        // SCL rising edges seen in this frame
  reg [9:0]  smp = 10'd0;                         // SDA sampled at each rising edge
  reg [7:0]  rxm = 8'd0;                          // last 8 bits of the 9 clocked bits
  reg        pushed = 1'b0;

  wire rise = sck && !sck_q;
  wire [9:0] smp_eff = (rise && active && nrise < 4'd10) ? (smp & ~(10'd1 << nrise)) | ({9'd0, sda_q} << nrise) : smp;
  wire [7:0] rxm_eff = (rise && active && nrise < 4'd9) ? {rxm[6:0], sda_q} : rxm;
  wire [3:0] nrise_eff = nrise + ((rise && active && nrise < 4'd10) ? 4'd1 : 4'd0);
  wire ack  = !smp_eff[8];                        // valid from the 9th rising edge on (k >= 72)

  wire endk = (k >= 7'd76) && ((ack && k == 7'd91) || (!ack && k == 7'd87));

  always @(posedge clk) begin
    sck_q <= sck; sda_q <= sda;
    if (!rst_n) begin
      active <= 1'b0; k <= 7'd0; nrise <= 4'd0; rxm <= 8'd0; pushed <= 1'b0;
    end else begin
      if (rise && active && nrise < 4'd10) begin smp[nrise] <= sda_q; nrise <= nrise + 1'b1; end
      if (rise && active && nrise < 4'd9) rxm <= {rxm[6:0], sda_q};
      if (rx_push) pushed <= 1'b1;
      if (tick) begin
        if (pop) begin active <= 1'b1; k <= 7'd0; byte_q <= tx_data; nrise <= 4'd0; pushed <= 1'b0; end
        else if (active) begin
          if (endk) active <= 1'b0; else k <= k + 1'b1;
        end
      end
    end
  end

  wire [6:0] kb   = k - 7'd4;
  wire [2:0] bidx = kb[5:3];
  wire exp_bit = byte_q[3'd7 - bidx];
  wire exp_scl = (k < 7'd4)  ? 1'b1 :
                 (k < 7'd68) ? ((k >= 7'd8) && (((k - 7'd8) & 7'd7) < 7'd4)) :
                 (k < 7'd72) ? 1'b0 :
                 (k < 7'd76) ? 1'b1 :
                 ack         ? (k >= 7'd84) : (k >= 7'd80);
  wire exp_sda = (k < 7'd4)  ? 1'b0 :
                 (k < 7'd68) ? exp_bit :
                 (k < 7'd76) ? 1'b1 :
                 ack         ? (k >= 7'd88) : (k >= 7'd84);

  always @* begin
    if (first) assume (!rst_n);
    if (!first && rst_n && pv && !pp) assume (tx_valid && tx_data == pd);
    // the target only drives SDA low inside the ACK slot
    if (!first) assume (slv_sda || (active && k >= 7'd68 && k < 7'd76));
  end

  always @* if (!first) begin
    if (active) begin
      assert (sck  == exp_scl);
      assert (line == exp_sda);
    end else begin
      assert (sck  == 1'b1);                      // bus idle: both released
      assert (line == 1'b1);
    end
    if (pop)     assert (tx_valid);
    if (pop)     assert (!active);
    if (rx_push) assert (active && k == 7'd75 && tick);
    if (rx_push) assert (rx_data == rxm_eff);      // the bits actually seen on the bus
    if (rx_push) assert (rx_data[0] == smp_eff[8]);// status bit = the ACK/NACK the target gave
    if (rx_push) assert (!pushed);
    if (active && k >= 7'd76) assert (pushed);       // completeness: the result is always handed to the host
  end

  // Inductive-strengthening invariants: GENERATED from the compiled table (sw/compiler/invgen.py).
  `include "invariants.vh"
  always @* assert (FRAME == 92);

`ifdef COVER
  // Non-vacuity: both paths are reachable (ACK and NACK), with ticks every cycle and byte 0xA5.
  always @* begin
    assume (tick); assume (tx_valid); assume (tx_data == 8'hA5);
    if (!first) assume (rst_n);
  end
  always @* if (!first) cover (active && k == 7'd91 && tick && byte_q == 8'hA5 && ack);
  always @* if (!first) cover (active && k == 7'd87 && tick && byte_q == 8'hA5 && !ack);
`endif
endmodule
