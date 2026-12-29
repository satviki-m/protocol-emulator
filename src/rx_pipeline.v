// rx_pipeline: the reverse of tx_pipeline.
//
//   line level --> [NRZI decode] --> [remove stuff bits] --> data bits --> [CRC check]
//
// Feed one received bit per `step`. `data_valid` says the bit is a real data/CRC bit (not a stuff bit).
// While `crc_en` is 1 every valid bit, including the received CRC bits, goes through the CRC register; at the end
// of a good frame the register holds crc_residue (`crc_ok` = 1).
`default_nettype none
module rx_pipeline (
    input  wire clk,
    input  wire rst_n,
    input  wire restart,
    input  wire step,
    input  wire level,
    input  wire stuff_en,
    input  wire [3:0] stuff_limit,   // stuffing rule (see stuff_tracker)
    input  wire       stuff_only_ones,
    input  wire nrzi_en,
    input  wire crc_en,
    input  wire [4:0]  crc_width,    // CRC settings (see crc_serial); crc_residue is what a good frame leaves in the register
    input  wire [15:0] crc_poly,
    input  wire [15:0] crc_init,
    input  wire [15:0] crc_residue,
    output wire data_valid,
    output wire data_bit,
    output wire stuff_error,
    output wire crc_ok,
    output wire [21:0] state_o       // {crc, stuff run, stuff last bit, NRZI previous level}: for the proof only
);
  // 1. NRZI decode
  wire decoded, nrzi_prev;
  nrzi_decoder nrzi (.clk(clk), .rst_n(rst_n && !restart), .step(step), .level(level), .data_out(decoded), .previous_level(nrzi_prev));
  wire wire_bit = nrzi_en ? decoded : level;

  // 2. remove stuff bits
  /* verilator lint_off UNUSEDSIGNAL */
  wire valid_after_stuffing, bit_after_stuffing, error;
  /* verilator lint_on UNUSEDSIGNAL */
  wire [3:0] run;  wire last;
  bit_destuffer destuffer (
      .limit(stuff_limit), .only_ones(stuff_only_ones), .clk(clk), .rst_n(rst_n), .restart(restart), .step(step && stuff_en), .wire_bit(wire_bit),
      .data_valid(valid_after_stuffing), .data_out(bit_after_stuffing), .stuff_error(error),
      .run_count(run), .last_bit(last));
  assign data_valid  = stuff_en ? valid_after_stuffing : step;
  assign data_bit    = wire_bit;
  assign stuff_error = error;

  // 3. CRC over every valid bit
  wire [15:0] crc, crc_next;
  crc_serial crc_unit (
      .clk(clk), .rst_n(rst_n), .restart(restart), .drain(1'b0),
      .step(data_valid && crc_en), .bit_in(data_bit),
      .width(crc_width), .poly(crc_poly), .init(crc_init), .crc(crc), .crc_next(crc_next));
  assign state_o = {crc, run, last, nrzi_prev};
  // Registered, from the value the CRC is about to take: decoding the width and comparing 16 bits in front of the
  // engine's next-state logic was too long a path for one clock (60 MHz). It follows the CRC register exactly; only a
  // change of the settings themselves shows a clock later.
  wire [15:0] good = crc_residue & (16'hFFFF >> (5'd16 - crc_width));
  reg         ok;
  always @(posedge clk) ok <= crc_next == good;
  assign crc_ok = ok;
`ifdef FORMAL
  reg        f_past = 1'b0;
  reg [15:0] f_good;
  always @(posedge clk) begin f_past <= 1'b1; f_good <= good; end
  always @(posedge clk) if (f_past && good == f_good) assert (ok == (crc == good));
`endif
endmodule
