// rx_pipeline: the reverse of tx_pipeline.
//
//   line level --> [NRZI decode] --> [remove stuff bits] --> data bits --> [CRC check]
//
// Feed one received bit per `step`. `data_valid` says the bit is a real data/CRC bit (not a stuff bit).
// While `crc_en` is 1 every valid bit, including the received CRC bits, goes through the CRC register; at the end
// of a good frame the register holds CRC_RESIDUE (`crc_ok` = 1).
`default_nettype none
module rx_pipeline #(
    parameter CRC_WIDTH = 15,
    parameter [CRC_WIDTH-1:0] CRC_POLY = 15'h4599,
    parameter [CRC_WIDTH-1:0] CRC_INIT = 15'h0000,
    parameter [CRC_WIDTH-1:0] CRC_RESIDUE = 15'h0000,
    parameter STUFF_LIMIT     = 5,
    parameter STUFF_ONLY_ONES = 0
) (
    input  wire clk,
    input  wire rst_n,
    input  wire restart,
    input  wire step,
    input  wire level,
    input  wire stuff_en,
    input  wire nrzi_en,
    input  wire crc_en,
    output wire data_valid,
    output wire data_bit,
    output wire stuff_error,
    output wire crc_ok
);
  // 1. NRZI decode
  wire decoded, nrzi_prev;
  nrzi_decoder nrzi (.clk(clk), .rst_n(rst_n && !restart), .step(step), .level(level), .data_out(decoded), .previous_level(nrzi_prev));
  wire wire_bit = nrzi_en ? decoded : level;

  // 2. remove stuff bits
  wire valid_after_stuffing, bit_after_stuffing, error;
  wire [3:0] unused_run;  wire unused_last;
  bit_destuffer #(.LIMIT(STUFF_LIMIT), .ONLY_ONES(STUFF_ONLY_ONES)) destuffer (
      .clk(clk), .rst_n(rst_n), .restart(restart), .step(step && stuff_en), .wire_bit(wire_bit),
      .data_valid(valid_after_stuffing), .data_out(bit_after_stuffing), .stuff_error(error),
      .run_count(unused_run), .last_bit(unused_last));
  assign data_valid  = stuff_en ? valid_after_stuffing : step;
  assign data_bit    = wire_bit;
  assign stuff_error = error;

  // 3. CRC over every valid bit
  wire [CRC_WIDTH-1:0] crc;
  crc_serial #(.WIDTH(CRC_WIDTH), .POLY(CRC_POLY), .INIT(CRC_INIT)) crc_unit (
      .clk(clk), .rst_n(rst_n), .restart(restart), .drain(1'b0),
      .step(data_valid && crc_en), .bit_in(data_bit), .crc(crc));
  assign crc_ok = (crc == CRC_RESIDUE);
endmodule
