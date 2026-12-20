// crc_serial: CRC computed one bit at a time (a shift register with feedback taps).
//
// Feed the message bits in the order they go on the wire. The register shifts left; the bit that falls out of the
// top is XORed with the incoming bit, and when that is 1 the polynomial is XORed in.
//   CAN-15 : WIDTH 15, POLY 15'h4599, INIT 0       (message bits MSB first)
//   USB-5  : WIDTH  5, POLY  5'h05,   INIT 5'h1F   (data bits LSB first; the register is sent inverted, MSB first)
//   USB-16 : WIDTH 16, POLY 16'h8005, INIT 16'hFFFF (same convention)
// To check a received frame, keep feeding bits through the CRC field too: a good frame leaves a fixed residue
// in the register (0 for CAN; 5'b01100 for USB-5; 16'h800D for USB-16).
`default_nettype none
module crc_serial #(
    parameter WIDTH = 15,
    parameter [WIDTH-1:0] POLY = 15'h4599,
    parameter [WIDTH-1:0] INIT = 15'h0000
) (
    input  wire             clk,
    input  wire             rst_n,
    input  wire             restart,   // reload INIT (start of a new frame)
    input  wire             step,      // shift in bit_in
    input  wire             drain,     // shift the register left without feedback (sends the CRC out, MSB first)
    input  wire             bit_in,
    output reg  [WIDTH-1:0] crc
);
  wire feedback = crc[WIDTH-1] ^ bit_in;

  always @(posedge clk) begin
    if (!rst_n || restart)
      crc <= INIT;
    else if (drain)
      crc <= {crc[WIDTH-2:0], 1'b0};
    else if (step)
      crc <= {crc[WIDTH-2:0], 1'b0} ^ (feedback ? POLY : {WIDTH{1'b0}});
  end
endmodule
