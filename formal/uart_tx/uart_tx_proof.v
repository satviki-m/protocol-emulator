// Program-level proof: UART 8N1 TX table (compiled from programs/uart_tx.sm) on the real engine RTL
// against the spec monitor, for every possible byte sequence and every tick pattern.
//
// Spec (in tick time, one bit = 8 ticks): after the engine takes a byte, the line is
//   low for 8 ticks (start), then the 8 data bits LSB first, 8 ticks each, then high for 8 ticks (stop).
// Outside a frame the line is high. The engine never takes a byte it was not offered,
// and never starts a frame inside another frame.
`default_nettype none
`include "table.vh"
module uart_tx_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  wire pop, line, sck, cs_n, rx_push;
  wire [7:0] rx_data, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0] c0;
  wire [4:0] dw;
  wire [7:0] sh;

  engine_slice #(.ABITS(ABITS)) dut (.pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF), .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
                                     .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b0), .miso2(1'b1),
                                     .pop(pop), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n),
                                     .state(state), .c0(c0), .dwell_o(dw), .sh_o(sh), .rx_o(rx_o));

  // ---------- environment assumptions (the host FIFO) ----------
  reg first = 1'b1;
  reg pv = 1'b0, pp = 1'b0;
  reg [7:0] pd = 8'd0;
  always @(posedge clk) begin
    first <= 1'b0;
    pv <= tx_valid;
    pp <= pop;
    pd <= tx_data;
  end
  always @* begin
    if (first) assume (!rst_n);
    // a byte that is offered stays offered, unchanged, until it is taken
    if (!first && rst_n && pv && !pp) assume (tx_valid && tx_data == pd);
  end

  // ---------- spec monitor ----------
  reg        active = 1'b0;
  reg [6:0]  k = 7'd0;
  reg [7:0]  byte_q = 8'd0;
  always @(posedge clk) begin
    if (!rst_n) begin
      active <= 1'b0;
      k      <= 7'd0;
    end else if (tick) begin
      if (pop) begin
        active <= 1'b1; k <= 7'd0; byte_q <= tx_data;
      end else if (active) begin
        if (k == 7'd79) active <= 1'b0; else k <= k + 1'b1;
      end
    end
  end

  wire [3:0] bitno = (k - 7'd8) >> 3;
  wire expected = (k < 7'd8)  ? 1'b0 :
                  (k < 7'd72) ? byte_q[bitno[2:0]] : 1'b1;

  always @* if (!first) begin
    if (active)  assert (line == expected);
    if (!active) assert (line == 1'b1);
    if (pop)     assert (tx_valid);      // only takes a byte that was offered
    if (pop)     assert (!active);       // never starts a frame inside a frame

  end

  // Inductive-strengthening invariants: GENERATED from the compiled table (sw/compiler/invgen.py).
  // They only help the induction; they are proved like any other assertion.
  `include "invariants.vh"
  // The frame length the program really has must equal the spec's (10 bits x 8 ticks).
  always @* assert (FRAME == 80);

`ifdef COVER
  // Non-vacuity check: with ticks every cycle and byte 0xA5 always offered, a full frame must be reachable.
  always @* begin
    assume (tick); assume (tx_valid); assume (tx_data == 8'hA5);
    if (!first) assume (rst_n);
  end
  always @* if (!first) cover (active && k == 7'd79 && tick && byte_q == 8'hA5);
`endif
endmodule
