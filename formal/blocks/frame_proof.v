// Proof (bounded, exhaustive): a frame of M free data bits plus its CRC, sent through tx_pipeline and read back by
// rx_pipeline, is received as exactly the data bits, with no stuffing error and a good CRC, whatever the data is.
// The transmitter is driven like a real program would: send a stuff bit whenever one is due, otherwise the next data
// bit, then the CRC bits, then any final stuff bit. Zero-latency link: the level goes straight from tx to rx.
`default_nettype none
module frame_proof #(
    parameter M = 11, parameter CW = 5, parameter [CW-1:0] POLY = 5'h05, parameter [CW-1:0] INIT = 5'h1F,
    parameter [CW-1:0] RESIDUE = 5'b01100, parameter INVERT = 1,
    parameter LIMIT = 6, parameter ONLY_ONES = 1, parameter NRZI = 1
) (
    input wire clk, input wire rst_n, input wire d
);
  reg first = 1'b1;  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  reg [7:0] sent_data = 8'd0, sent_crc = 8'd0;     // data bits and CRC bits sent so far
  reg       started = 1'b0, done = 1'b0;

  wire stuff_due, level;
  wire all_sent = (sent_data == M) && (sent_crc == CW);
  wire [1:0] kind = stuff_due ? 2'd3 : (sent_data < M) ? 2'd1 : 2'd2;
  wire sending = started && !done && !(all_sent && !stuff_due);
  wire restart = !started;

  tx_pipeline tx (
      .clk(clk), .rst_n(rst_n), .restart(restart), .send(sending), .kind(kind), .data_bit(d),
      .stuff_en(1'b1), .stuff_limit(LIMIT), .stuff_only_ones(ONLY_ONES != 0), .nrzi_en(NRZI != 0),
      .crc_width(CW), .crc_poly(POLY), .crc_init(INIT), .crc_invert(INVERT != 0),
      .level(level), .stuff_due(stuff_due));

  wire data_valid, data_bit, stuff_error, crc_ok;
  rx_pipeline rx (
      .clk(clk), .rst_n(rst_n), .restart(restart), .step(sending), .level(level),
      .stuff_en(1'b1), .stuff_limit(LIMIT), .stuff_only_ones(ONLY_ONES != 0), .nrzi_en(NRZI != 0), .crc_en(1'b1),
      .crc_width(CW), .crc_poly(POLY), .crc_init(INIT), .crc_residue(RESIDUE),
      .data_valid(data_valid), .data_bit(data_bit), .stuff_error(stuff_error), .crc_ok(crc_ok));

  always @(posedge clk) begin
    if (!rst_n) begin sent_data <= 8'd0; sent_crc <= 8'd0; started <= 1'b0; done <= 1'b0; end
    else begin
      started <= 1'b1;
      if (sending && kind == 2'd1) sent_data <= sent_data + 8'd1;
      if (sending && kind == 2'd2) sent_crc  <= sent_crc  + 8'd1;
      if (started && all_sent && !stuff_due) done <= 1'b1;
    end
  end

  always @* if (!first && rst_n) begin
    assert (!stuff_error);
    if (sending) begin
      assert (data_valid == (kind != 2'd3));                 // exactly the stuff bits are dropped
      if (kind == 2'd1) assert (data_bit == d);              // data comes back unchanged
    end
    if (done) assert (crc_ok);                               // the CRC of the whole frame checks out
  end
  // progress: with reset released the frame is finished within BOUND cycles, whatever the data is, so the asserts on
  // `done` and on the received bits are reached (BOUND: data + CRC + the most stuff bits + start and finish)
  localparam integer BOUND = M + CW + (M + CW) / (LIMIT - 1) + 3;
  reg [7:0] age = 8'd0;
  always @(posedge clk) age <= !rst_n ? 8'd0 : (age == 8'd255) ? age : age + 8'd1;
  always @* if (!first && rst_n && age >= BOUND) assert (done);
  always @* if (!first) cover (done);
endmodule
