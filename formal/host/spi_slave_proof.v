// Proof: host_spi_slave turns SPI mode 0 traffic into register accesses, for any bytes, any register values and any
// timing inside these rules (assumed; H = HALF chip clocks):
//   * every SCK level lasts at least H clocks while CS_N is low; CS_N changes only while SCK has been low for H clocks
//     and SCK stays low for H clocks after; MOSI does not change while SCK is high
// Spec, from the module header. Every 16 SCK pulses while CS_N is low are one access, first byte = {write, address}:
//   * write: exactly one wr_pulse after the 16th rising edge, with that address and the second byte
//   * read: the value of the register one clock after the address completes (`load`) is what the host then reads on
//     MISO at rising edges 9..16, MSB first; exactly one rd_pulse, after the 16th rising edge
//   * no other pulses, and none while CS_N is high
// The synchronisers are modelled as two flip-flops in one clock domain: metastability is not covered.
`default_nettype none
module spi_slave_proof #(parameter HALF = 3) (
    input wire       clk,
    input wire       rst_n,
    input wire       sck,
    input wire       csn,
    input wire       mosi,
    input wire [7:0] rdata,
    output wire       mon_miso,     // the mon_* outputs are for spi_cover.v
    output wire       mon_wr,
    output wire       mon_rd,
    output wire [6:0] mon_addr,
    output wire [7:0] mon_wdata
);
  wire miso, wr_pulse, rd_pulse, load;
  wire [6:0] addr;
  wire [7:0] wdata;
  assign mon_miso = miso;
  assign mon_wr = wr_pulse;
  assign mon_rd = rd_pulse;
  assign mon_addr = addr;
  assign mon_wdata = wdata;
  host_spi_slave dut (.clk(clk), .rst_n(rst_n), .sck_i(sck), .csn_i(csn), .mosi_i(mosi), .miso_o(miso),
                      .addr(addr), .wdata(wdata), .wr_pulse(wr_pulse), .rd_pulse(rd_pulse), .load(load), .rdata(rdata));
  (* keep *) wire [3:0] p_count;                        // connected in the script: induction needs the engine room
  (* keep *) wire [7:0] p_in, p_out;
  (* keep *) wire       p_write, p_load;
  (* keep *) wire [2:0] p_sck;
  (* keep *) wire [1:0] p_csn, p_mosi;

  // the pins as the chip sees them: two flip-flops late, and one more to find edges
  reg c1 = 0, c2 = 0, c3 = 0, s1 = 1, s2 = 1, d1 = 0, d2 = 0;
  always @(posedge clk) begin
    c1 <= sck; c2 <= c1; c3 <= c2; s1 <= csn; s2 <= s1; d1 <= mosi; d2 <= d1;
  end
  wire active = rst_n && !s2;
  wire rise = active && c2 && !c3;
  wire fall = active && !c2 && c3;

  reg [3:0] n = 4'd0;               // rising edges of this access
  reg [7:0] sh = 8'd0;              // the bits, newest in bit 0
  reg       write = 1'b0;
  reg [6:0] a = 7'd0;
  reg       loading = 1'b0;         // a read address completed at the last clock
  reg [7:0] value = 8'd0;           // the register value the host is to receive
  reg       have = 1'b0;            // ... one has been taken since CS_N fell
  reg       expect_wr = 1'b0, expect_rd = 1'b0;
  reg [7:0] expect_data = 8'd0;
  wire [7:0] byte_in = {sh[6:0], d2};
  always @(posedge clk) begin
    expect_wr <= 1'b0; expect_rd <= 1'b0;
    if (!active) begin n <= 4'd0; loading <= 1'b0; have <= 1'b0; write <= 1'b0; end
    else begin
      if (rise) begin
        sh <= byte_in; n <= n + 4'd1;
        if (n == 4'd7) begin write <= byte_in[7]; a <= byte_in[6:0]; loading <= !byte_in[7]; end
        if (n == 4'd15 && write) begin expect_wr <= 1'b1; expect_data <= byte_in; end
      end
      if (rise && n == 4'd15 && !write) expect_rd <= 1'b1;
      if (loading) begin value <= rdata; have <= 1'b1; loading <= 1'b0; end
    end
  end

  // ---- host rules ----
  reg [3:0] held = 4'd0;            // clocks SCK has had its level
  reg [3:0] idle = 4'd0;            // clocks since CS_N last changed
  reg       sck_q = 1'b0, csn_q = 1'b1, mosi_q = 1'b0;
  always @(posedge clk) begin
    sck_q <= sck; csn_q <= csn; mosi_q <= mosi;
    held <= (sck != sck_q) ? 4'd1 : (held == 4'd15) ? held : held + 4'd1;
    idle <= (csn != csn_q) ? 4'd1 : (idle == 4'd15) ? idle : idle + 4'd1;
  end
  reg [2:0] age = 3'd0;             // clocks since the start, up to 4: the synchronisers have flushed
  always @(posedge clk) if (age != 3'd4) age <= age + 3'd1;
  always @* begin
    if (age < 3'd4) assume (!rst_n && csn && !sck);
    else assume (rst_n);
    if (sck != sck_q && !csn && !csn_q) assume (held >= HALF);
    if (csn != csn_q) assume (!sck && !sck_q && held >= HALF);
    if (sck != sck_q) assume (idle >= HALF);
    if (sck && sck_q) assume (mosi == mosi_q);
  end

  // ---- claims ----
  wire host_rise = !csn && sck && !sck_q;
  always @* if (age == 3'd4) begin
    assert (wr_pulse == expect_wr);
    if (wr_pulse) assert (addr == a && wdata == expect_data);
    assert (rd_pulse == expect_rd);
    if (active) assert (load == loading);
    if (rd_pulse) assert (addr == a && !write);
    if (host_rise && n >= 4'd8 && !write) assert (have && miso == value[4'd15 - n]);      // what the host reads
    if (!active && !c2) assert (!loading);
  end

  // ---- what induction needs ----
  reg p_valid = 1'b0;
  always @(posedge clk) p_valid <= 1'b1;
  wire [7:0] got_mask = (n >= 4'd8) ? 8'hFF : (8'd1 << n) - 8'd1;
  wire [3:0] shifts = c3 ? n - 4'd8 : n - 4'd7;                      // MISO shifts done in this byte
  always @* if (age == 3'd4) begin
    assert (p_sck == {c3, c2, c1} && p_csn == {s2, s1} && p_mosi == {d2, d1});
    assert (p_count == n && p_write == write && p_load == loading);
    assert (((p_in ^ sh) & got_mask) == 0);
    if (n >= 4'd8) assert (addr == a && sh == sh);
    if (n == 4'd0) assert (!loading);
    if (loading) assert (n == 4'd8 && !write && held <= 4'd3 && c3 && sck_q == c1);
    if (!write && n >= 4'd8 && !loading) begin
      assert (have);
      if (shifts == 0) assert (p_out == value);
      else             assert (p_out == (value << shifts) && miso == value[4'd8 - shifts]);
    end
  end
  always @* if (age == 3'd4) begin
    cover (wr_pulse);
    cover (host_rise && n == 4'd15 && !write && value == 8'hA5);
  end
endmodule
