// crc_serial: CRC computed one bit at a time (a shift register with feedback taps).
//
// Feed the message bits in the order they go on the wire. The register shifts left; the bit that falls out of the
// top is XORed with the incoming bit, and when that is 1 the polynomial is XORed in.
// Width (1..16), polynomial and start value are inputs, so the same hardware serves any CRC up to 16 bits:
//   CAN-15 : width 15, poly 15'h4599, init 0       (message bits MSB first)
//   USB-5  : width  5, poly  5'h05,   init 5'h1F   (data bits LSB first; the register is sent inverted, MSB first)
//   USB-16 : width 16, poly 16'h8005, init 16'hFFFF (same convention)
// To check a received frame, keep feeding bits through the CRC field too: a good frame leaves a fixed residue
// in the register (0 for CAN; 5'b01100 for USB-5; 16'h800D for USB-16).
// `poly` and `init` only use their low `width` bits. Change them only while no frame is in progress.
`default_nettype none
module crc_serial (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        restart,   // reload init (start of a new frame)
    input  wire        step,      // shift in bit_in
    input  wire        drain,     // shift the register left without feedback (sends the CRC out, MSB first)
    input  wire        bit_in,
    input  wire [4:0]  width,     // 1..16
    input  wire [15:0] poly,
    input  wire [15:0] init,
    output reg  [15:0] crc,
    output wire [15:0] crc_next   // what `crc` holds after this clock
);
  wire [15:0] mask_now = 16'hFFFF >> (5'd16 - width);       // the low `width` bits
  wire [3:0]  msb      = width[3:0] - 4'd1;                  // width 16 wraps to bit 15
  // What shifting needs from `width`, kept in flip-flops: decoding it in front of the feedback was too long a path for one
  // clock (60 MHz). The width is a setting that does not change during a frame.
  reg  [15:0] mask, top_bit;
  always @(posedge clk) begin
    mask    <= mask_now;
    top_bit <= 16'h0001 << msb;
  end
  wire        top     = |(crc & top_bit);
  wire        feedback = top ^ bit_in;
  wire [15:0] shifted = {crc[14:0], 1'b0} & mask;

  assign crc_next = (!rst_n || restart) ? init & mask_now :
                    drain               ? shifted :
                    step                ? shifted ^ (feedback ? (poly & mask) : 16'd0) : crc;

  always @(posedge clk) crc <= crc_next;
`ifdef FORMAL
  reg       f_past = 1'b0;
  reg [4:0] f_width;
  always @(posedge clk) begin f_past <= 1'b1; f_width <= width; end
  always @(posedge clk) if (f_past && width == f_width) assert (mask == mask_now && top_bit == 16'h0001 << msb);
`endif
endmodule
