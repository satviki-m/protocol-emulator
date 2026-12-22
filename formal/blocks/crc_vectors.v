// Test (not a proof): the bit-serial CRC reproduces the published check values for the message "123456789".
// Catalogue values: CRC-15/CAN 0x059E, CRC-5/USB 0x19, CRC-16/USB 0xB4C8. For the reflected (USB) ones the catalogue
// result is the bit-reversal of the register, XORed with the final XOR value; the expectations below apply that.
`default_nettype none
module crc_vectors (input wire clk);
  localparam [71:0] MSG = "123456789";          // 9 bytes, first character in the top byte
  reg [6:0] n = 7'd0;                           // bits fed so far
  reg       first = 1'b1;
  wire [2:0] bit_in_byte = n[2:0];
  wire [3:0] byte_no     = n[6:3];
  wire [7:0] cur_byte    = MSG[71 - 8*byte_no -: 8];
  wire bit_msb = cur_byte[7 - bit_in_byte];     // MSB first (CAN)
  wire bit_lsb = cur_byte[bit_in_byte];         // LSB first (USB)
  wire feeding = (n < 7'd72);
  wire rst_n = !first;

  wire [15:0] can_crc, usb5_crc, usb16_crc;
  crc_serial can   (.width(5'd15), .poly(16'h4599), .init(16'h0000), .clk(clk), .rst_n(rst_n), .restart(1'b0), .drain(1'b0), .step(feeding), .bit_in(bit_msb), .crc(can_crc));
  crc_serial usb5  (.width(5'd5),  .poly(16'h0005), .init(16'h001F), .clk(clk), .rst_n(rst_n), .restart(1'b0), .drain(1'b0), .step(feeding), .bit_in(bit_lsb), .crc(usb5_crc));
  crc_serial usb16 (.width(5'd16), .poly(16'h8005), .init(16'hFFFF), .clk(clk), .rst_n(rst_n), .restart(1'b0), .drain(1'b0), .step(feeding), .bit_in(bit_lsb), .crc(usb16_crc));

  function [4:0]  rev5 (input [4:0] v);  integer i; begin for (i = 0; i < 5; i = i + 1)  rev5[i]  = v[4 - i];  end endfunction
  function [15:0] rev16(input [15:0] v); integer i; begin for (i = 0; i < 16; i = i + 1) rev16[i] = v[15 - i]; end endfunction

  always @(posedge clk) begin first <= 1'b0; if (!first && feeding) n <= n + 7'd1; end

  always @* if (!first && n == 7'd72) begin
    assert (can_crc == 16'h059E);
    assert ((rev5(usb5_crc[4:0]) ^ 5'h1F) == 5'h19);
    assert ((rev16(usb16_crc) ^ 16'hFFFF) == 16'hB4C8);
  end
  // the harness has to actually get there: a deadline (checked in the bounded run) as well as the cover
  reg [6:0] cyc = 7'd0;
  always @(posedge clk) if (cyc != 7'd127) cyc <= cyc + 7'd1;
  always @* if (cyc == 7'd74) assert (n == 7'd72);
  always @* if (!first) cover (n == 7'd72);
endmodule
