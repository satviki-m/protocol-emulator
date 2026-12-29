// Program-level proof: the SPI mode 0 peripheral (programs/spi_peripheral_mode0.sm) on the real engine RTL, for any
// bytes in both directions, any tick pattern and any SCK timing that keeps the rules below.
//
// The controller and the host as seen at the ticks (assumptions, taken from the program's header):
//   * SCK is low when the engine is enabled; every SCK level, the first low one included, lasts at least 4 ticks
//   * mode 0: MOSI does not change while SCK is high
//   * a reply byte stays in the transmit FIFO until the engine takes it; before the first rising edge of a byte, a reply
//     that is still waiting there has waited at least 8 ticks (or is not there at all)
// Claims:
//   * MISO carries the reply byte MSB first: bit i is out before the i-th rising edge and holds while SCK is high
//   * the reply is the byte taken from the FIFO for this byte, 0x00 if none was waiting
//   * after the 8th rising edge the host gets exactly one byte: the 8 MOSI bits, MSB first
//   * the engine takes at most one reply per byte, and only between bytes while SCK is low
// Not covered: SCK pulses that are not a whole number of bytes (there is no chip select to re-align on).
`default_nettype none
`include "table.vh"
module spi_peripheral_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       mosi,
    input wire       sck,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    output wire       pop_o,          // for spi_peripheral_cover.v
    output wire       rx_push_o,
    output wire [7:0] rx_data_o,
    output wire       miso_o
);
  localparam IDLE = 0, EMPTY = 1, LOAD = 2, FIRST = 3, LOW = 4, BIT = 5, HIGH = 6, NEXT = 7, DONE = 8, END = 9;

`ifdef CPOL
  wire             sck_pin = !sck;  // mode 2 is mode 0 with the clock upside down: `sck` below is then the inverted pin
`else
  wire             sck_pin = sck;
`endif
  wire             pop, rx_push, line;
  wire [7:0]       rx_data, rx_o, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(mosi), .miso2(sck_pin),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .state(state), .c0(c0), .dwell_o(dwell),
      .sh_o(sh), .rx_o(rx_o));
  assign pop_o = pop;
  assign rx_push_o = rx_push;
  assign rx_data_o = rx_data;
  assign miso_o = line;

  // ---------- what the pins and the FIFO have done, in ticks ----------
  reg       sck_q = 1'b0;           // SCK at the last tick
  reg       mosi_q = 1'b0;          // MOSI at the last tick
  reg [3:0] held = 4'd0;            // ticks SCK has had that level (stops at 15)
  reg [3:0] np = 4'd0;              // rising edges of the current byte, until the falling edge after the 8th
  reg [7:0] got = 8'd0;             // MOSI bits at those edges, the newest in bit 0
  reg       loaded = 1'b0;          // a reply was taken for the current byte
  reg [7:0] taken = 8'd0;
  reg [3:0] age = 4'd0;             // ticks the byte at the head of the transmit FIFO has been waiting
  reg [3:0] since = 4'd0;           // ... and, for the taken one, ticks since it started waiting

  wire rise = tick && sck && !sck_q;
  wire fall = tick && !sck && sck_q;
  wire ends = fall && np == 4'd8;
  wire [7:0] reply = loaded ? taken : 8'h00;

  function [3:0] inc(input [3:0] v);
    inc = (v == 4'd15) ? v : v + 4'd1;
  endfunction

  always @(posedge clk)
    if (!rst_n) begin
      sck_q <= 1'b0; mosi_q <= 1'b0; held <= 4'd0; np <= 4'd0; got <= 8'd0; loaded <= 1'b0; age <= 4'd0; since <= 4'd0;
    end else if (tick) begin
      sck_q <= sck; mosi_q <= mosi;
      held <= (sck != sck_q) ? 4'd1 : inc(held);
      if (rise) begin np <= np + 4'd1; got <= {got[6:0], mosi}; end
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
      if (rise || fall) assume (held >= 4'd4);                            // SCK half period
      if (tick && sck && sck_q) assume (mosi == mosi_q);                  // mode 0
      if (rise && np == 4'd0) begin                                       // a reply is queued early enough, or not at all
        if (loaded) assume (since >= 4'd8);
        else        assume (!tx_valid || age >= 4'd8);
      end
    end
  end

  // ---------- claims ----------
  always @* if (!first && rst_n) begin
    if (rise) begin
      assert (np <= 4'd7);
      assert (line == reply[3'd7 - np[2:0]]);                             // the bit is out before the edge
      if (np == 4'd0 && !loaded) assert (!tx_valid);                      // no reply only if none was waiting
    end
    if (sck_q && np != 4'd0) assert (line == reply[4'd8 - np]);           // and holds while SCK is high
    assert (rx_push == (tick && np == 4'd8 && sck_q && held == 4'd1));    // one byte, the tick after the 8th edge
    if (rx_push) assert (rx_data == got);
    if (pop) assert (tx_valid && np == 4'd0 && !loaded && !sck);
  end

`ifndef SPEC_ONLY
  // ---------- where in the byte each state is (what induction needs) ----------
  wire [7:0] low_mask = (8'd1 << np) - 8'd1;                              // np == 8 gives all ones
  wire [7:0] shifted  = reply << np;                                      // the reply without the bits already counted
  wire [7:0] shifted1 = shifted << 1;
  wire       cur_bit  = reply[3'd7 - np[2:0]];
  wire       prev_bit = reply[4'd8 - np];

  always @* if (!first) begin
    assert (np <= 4'd8);
    assert (dwell == 0);
    if (loaded) assert (since != 4'd0);
    case (state)
      IDLE:  assert (!sck_q && np == 0 && !loaded && sh == 0 && line == 0 && (held <= 4'd1 || age == 0));
      EMPTY: assert (sck_q && held == 4'd1 && np == 1 && !loaded && sh == 0 && line == 0 && c0 == 8 && got[0] == mosi_q);
      LOAD:  assert (!sck_q && np == 0 && loaded && sh == reply && line == 0 && (held <= 4'd2 || since == 4'd1));
      FIRST: assert (!sck_q && np == 0 && loaded && sh == {reply[6:0], 1'b0} && line == reply[7] && c0 == 8 &&
                     (held <= 4'd3 || since <= 4'd2));
      LOW:   assert (!sck_q && np <= 7 && (np != 0 || loaded) && c0 == 4'd8 - np && line == cur_bit && sh == shifted1 &&
                     ((rx_o ^ got) & low_mask) == 0);
      BIT:   assert (sck_q && np >= 1 && c0 == 4'd8 - np && line == prev_bit && sh == shifted &&
                     ((rx_o ^ got) & low_mask) == 0 && (held == 4'd1 || (held == 4'd2 && np == 1)));
      HIGH:  assert (sck_q && np >= 1 && np <= 7 && c0 == 4'd8 - np && line == prev_bit && sh == shifted &&
                     ((rx_o ^ got) & low_mask) == 0);
      NEXT:  assert (!sck_q && held == 4'd1 && np >= 1 && np <= 7 && c0 == 4'd8 - np && line == cur_bit &&
                     sh == shifted1 && ((rx_o ^ got) & low_mask) == 0);
      DONE:  assert (sck_q && np == 8 && c0 == 0 && line == reply[0] && sh == 0 && rx_o == got &&
                     (held == 4'd2 || held == 4'd3));
      END:   assert (sck_q && np == 8 && line == reply[0] && sh == 0 && held >= 4'd3);
      default: assert (0);
    endcase
  end
`endif
endmodule
