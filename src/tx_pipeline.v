// tx_pipeline: everything between "the next bit of the frame" and "the level on the wire", for one transmitter.
//
//   data bit --> [CRC] --> [bit stuffing] --> [NRZI] --> line level
//
// The engine sends one bit per `send` pulse and says what kind of bit it is:
//   KIND_RAW   a bit that is not part of the CRC (for example a USB SYNC pattern)
//   KIND_DATA  a bit that is part of the CRC (the CRC register absorbs it)
//   KIND_CRC   the next bit of the CRC register, MSB first (inverted if crc_invert, as USB does)
//   KIND_STUFF the stuff bit the stuffer asked for (the program sends this when `stuff_due` is 1)
// `stuff_due` is a condition the program branches on: when it is 1 the next bit must be KIND_STUFF.
// Stuffing and NRZI can be switched off with `stuff_en` / `nrzi_en`, so one pipeline serves UART-like and CAN/USB-like frames.
`default_nettype none
module tx_pipeline (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       restart,      // start of a frame: CRC, stuffer and NRZI forget everything
    input  wire       send,         // send one bit this cycle
    input  wire [1:0] kind,         // see KIND_* below
    input  wire       data_bit,     // the bit, for KIND_RAW and KIND_DATA
    input  wire       stuff_en,
    input  wire [3:0] stuff_limit,  // stuffing rule (see stuff_tracker)
    input  wire       stuff_only_ones,
    input  wire       nrzi_en,
    input  wire [4:0]  crc_width,   // CRC settings (see crc_serial); crc_invert sends the CRC inverted, as USB does
    input  wire [15:0] crc_poly,
    input  wire [15:0] crc_init,
    input  wire        crc_invert,
    output wire       level,        // line level for this bit time
    output wire       stuff_due,    // the next bit must be KIND_STUFF
    output wire [20:0] state_o      // {crc, stuff run, stuff last bit}: for the proof only
);
  /* verilator lint_off UNUSEDSIGNAL */
  localparam [1:0] KIND_RAW = 2'd0, KIND_DATA = 2'd1, KIND_CRC = 2'd2, KIND_STUFF = 2'd3;
  /* verilator lint_on UNUSEDSIGNAL */

  wire [15:0] crc;
  wire stuff_bit, due;
  wire [3:0] run;  wire last;

  // 1. which bit goes on the wire (before NRZI)
  wire [3:0] crc_msb = crc_width[3:0] - 4'd1;                        // width 16 wraps to bit 15
  wire crc_out_bit = crc[crc_msb] ^ crc_invert;
  wire wire_bit    = (kind == KIND_CRC)   ? crc_out_bit :
                     (kind == KIND_STUFF) ? stuff_bit   : data_bit;

  // 2. the CRC absorbs data bits, or shifts out while its own bits are sent
  crc_serial crc_unit (
      .clk(clk), .rst_n(rst_n), .restart(restart),
      .step(send && kind == KIND_DATA), .drain(send && kind == KIND_CRC), .bit_in(data_bit),
      .width(crc_width), .poly(crc_poly), .init(crc_init), .crc(crc),
      /* verilator lint_off PINCONNECTEMPTY */ .crc_next() /* verilator lint_on PINCONNECTEMPTY */);

  // 3. the stuffer watches every bit that goes on the wire
  stuff_tracker stuffer (
      .limit(stuff_limit), .only_ones(stuff_only_ones), .clk(clk), .rst_n(rst_n), .restart(restart), .step(send && stuff_en), .wire_bit(wire_bit),
      .stuff_due(due), .stuff_bit(stuff_bit), .run_count(run), .last_bit(last));
  assign state_o = {crc, run, last};
  assign stuff_due = stuff_en && due;

  // 4. NRZI turns the bit into a line level
  /* verilator lint_off UNUSEDSIGNAL */
  wire nrzi_level, nrzi_prev;
  /* verilator lint_on UNUSEDSIGNAL */
  nrzi_encoder nrzi (.clk(clk), .rst_n(rst_n && !restart), .step(send), .data_in(wire_bit), .level(nrzi_level), .previous_level(nrzi_prev));
  assign level = nrzi_en ? nrzi_level : wire_bit;
endmodule
