// Program-level proof: the SPI peripheral with CPHA = 1 (programs/spi_peripheral_mode1.sm, and mode 3 with -DCPOL) on the
// real engine RTL, for any bytes in both directions, any tick pattern and any SCK timing that keeps the rules below.
// `sck` is the clock with its idle level taken as 0: for mode 3 the pin is its inverse.
//
// Assumptions (from the program's header), at the ticks:
//   * SCK idles when the engine is enabled; every SCK level, the first one included, lasts at least 4 ticks
//   * CPHA 1: MOSI does not change from a trailing edge to the next leading edge
//   * a reply stays in the transmit FIFO until taken; at the first leading edge of a byte, a reply has waited at least 8
//     ticks or is not there at all
// Claims:
//   * bit i of the reply (MSB first; 0x00 if none was waiting) is on MISO at the i-th trailing edge and until the next
//     leading edge
//   * after the 8th trailing edge the host gets exactly one byte: the MOSI bits at the 8 trailing edges, MSB first
//   * the engine takes at most one reply per byte, and only between bytes
`default_nettype none
`include "table.vh"
module spi_cpha1_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       mosi,
    input wire       sck,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, LOAD = 1, ARMED = 2, FIRST = 3, LEAD = 4, BIT = 5, TRAIL = 6, NEXT = 7, DONE = 8;

  wire             pop, rx_push, line;
  wire [7:0]       rx_data, rx_o, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
`ifdef CPOL
  wire             sck_pin = !sck;
`else
  wire             sck_pin = sck;
`endif

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(mosi), .miso2(sck_pin),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .dwell_o(dwell),
      .sh_o(sh), .rx_o(rx_o));

  // ---------- what the pins and the FIFO have done, in ticks ----------
  reg       sck_q = 1'b0;           // SCK at the last tick
  reg       mosi_q = 1'b0;          // MOSI at the last tick
  reg [3:0] held = 4'd0;            // ticks SCK has had that level (stops at 15)
  reg [3:0] np = 4'd0;              // leading edges of the current byte; 0 again from the 8th trailing edge on
  reg [7:0] got = 8'd0;             // MOSI at the trailing edges, the newest in bit 0
  reg       full = 1'b0;            // the last tick had the 8th trailing edge
  reg       loaded = 1'b0;          // a reply was taken for the current byte
  reg [7:0] taken = 8'd0;
  reg [3:0] age = 4'd0;             // ticks the byte at the head of the transmit FIFO has been waiting
  reg [3:0] since = 4'd0;           // ... and, for the taken one, ticks since it started waiting

  wire lead  = tick && sck && !sck_q;
  wire trail = tick && !sck && sck_q;
  wire ends  = trail && np == 4'd8;
  wire [7:0] reply = loaded ? taken : 8'h00;

  function [3:0] inc(input [3:0] v);
    inc = (v == 4'd15) ? v : v + 4'd1;
  endfunction

  always @(posedge clk)
    if (!rst_n) begin
      sck_q <= 1'b0; mosi_q <= 1'b0; held <= 4'd0; np <= 4'd0; got <= 8'd0; full <= 1'b0; loaded <= 1'b0; age <= 4'd0;
      since <= 4'd0;
    end else if (tick) begin
      sck_q <= sck; mosi_q <= mosi;
      held <= (sck != sck_q) ? 4'd1 : inc(held);
      if (lead) np <= np + 4'd1;
      if (trail) got <= {got[6:0], mosi};
      full <= ends;
      if (ends) begin np <= 4'd0; loaded <= 1'b0; end
      age <= (tx_valid && !pop) ? inc(age) : 4'd0;
      if (pop) begin loaded <= 1'b1; taken <= tx_data; since <= inc(age); end
      else since <= inc(since);
    end

  // ---------- assumptions ----------
  reg first = 1'b1;
  reg pv = 1'b0, pp = 1'b0;
  reg [7:0] pd = 8'd0;
  always @(posedge clk) begin first <= 1'b0; pv <= rst_n && tx_valid; pp <= pop; pd <= tx_data; end

  initial assume (!rst_n);
  always @* begin
    if (first) assume (!rst_n);
    if (!first && rst_n) begin
      if (pv && !pp) assume (tx_valid && tx_data == pd);                  // FIFO: waits until taken
      if (lead || trail) assume (held >= 4'd4);                           // SCK half period
      if (tick && !sck && !sck_q) assume (mosi == mosi_q);                // CPHA 1
      if (lead && np == 4'd0) begin                                       // a reply is queued early enough, or not at all
        if (loaded) assume (since >= 4'd8);
        else        assume (!tx_valid || age >= 4'd8);
      end
    end
  end

  // ---------- claims ----------
  wire cur_bit = np != 4'd0 && reply[4'd8 - np];
  always @* if (!first && rst_n) begin
    if (trail) assert (np >= 4'd1 && np <= 4'd8 && line == cur_bit);      // the bit is there at the sampling edge
    if (!sck_q && np != 4'd0) assert (line == cur_bit);                   // and holds until the next leading edge
    if (lead && np == 4'd0 && !loaded) assert (!tx_valid);                // no reply only if none was waiting
    assert (rx_push == (tick && full));                                   // one byte, the tick after the 8th trailing edge
    if (rx_push) assert (rx_data == got);
    if (pop) assert (tx_valid && np == 4'd0 && !loaded && !sck);
  end

`ifndef SPEC_ONLY
  // ---------- where in the byte each state is (what induction needs) ----------
  wire [7:0] seen  = (8'd1 << np) - 8'd1;                                 // MOSI bits taken once np trailing edges are done
  wire [7:0] seen1 = seen >> 1;                                           // ... and one fewer
  wire [7:0] left  = reply << np;                                         // the reply without the bits already put out

  always @* if (!first) begin
    assert (dwell == 0);
    assert (np <= 4'd8);
    assert (!full || (state == BIT && np == 0));
    if (loaded) assert (since != 4'd0);
    case (state)
      IDLE:  assert (!sck_q && np == 0 && !loaded && sh == 0 && line == 0 && (held <= 4'd3 || age == 0));
      LOAD:  assert (!sck_q && np == 0 && loaded && sh == reply && line == 0 && (held <= 4'd4 || since == 4'd1));
      ARMED: assert (loaded && sh == reply && line == 0 &&
                     ((!sck_q && np == 0) || (sck_q && np == 1 && held == 4'd1)));
      FIRST: assert (sck_q && np == 1 && held <= 4'd2 && c0 == 8 && line == cur_bit && sh == left);
      LEAD:  assert (sck_q && np >= 1 && c0 == 4'd9 - np && line == cur_bit && sh == left && ((rx_o ^ got) & seen1) == 0);
      BIT:   if (np == 0) assert (!sck_q && held == 4'd1 && full && c0 == 0 && sh == 0 && !loaded && rx_o == got);
             else assert (!sck_q && held == 4'd1 && np <= 7 && c0 == 4'd8 - np && line == cur_bit && sh == left &&
                          ((rx_o ^ got) & seen) == 0);
      TRAIL: assert (!sck_q && np >= 1 && np <= 7 && c0 == 4'd8 - np && line == cur_bit && sh == left &&
                     ((rx_o ^ got) & seen) == 0);
      NEXT:  assert (sck_q && held == 4'd1 && np >= 2 && c0 == 4'd9 - np && line == cur_bit && sh == left &&
                     ((rx_o ^ got) & seen1) == 0);
      DONE:  assert (!sck_q && np == 0 && held == 4'd2 && !loaded && sh == 0 && c0 == 0);
      default: assert (0);
    endcase
  end
`endif

`ifdef COVER
  `define SCRIPT
`endif
`ifdef SPEC_ONLY
  `define SCRIPT
`endif
`ifdef SCRIPT
  // Scripted traffic for the cover and for the mutants: a tick every clock, the shortest half period (4 ticks), reply 0x35
  // queued before the first byte and nothing after it, MOSI 0xA6 then 0x97.
  localparam [15:0] OUT = 16'hA697;
  reg [9:0] t = 10'd0;
  reg       queued = 1'b1;
  always @(posedge clk) if (rst_n) begin
    t <= t + 10'd1;
    if (pop) queued <= 1'b0;
  end
  wire [9:0] k = t - 10'd16;
  wire       busy = t >= 10'd16 && k < 10'd128;
  always @* begin
    if (!first) assume (rst_n);
    assume (tick && tx_valid == queued && tx_data == 8'h35);
    assume (sck == (busy && !k[2]));
    assume (mosi == (t < 10'd16 ? 1'b0 : busy ? OUT[4'd15 - k[6:3]] : OUT[0]));
  end
  reg [1:0] n = 2'd0;
  always @(posedge clk) if (rx_push && n != 2'd3) n <= n + 2'd1;
  always @* if (!first && t == 10'd150) assert (n == 2);
`ifdef COVER
  always @* cover (t == 10'd150 && n == 2 && got == 8'h97);
`endif
`endif
endmodule
