// Program-level proof: uart_tx_2stop and uart_tx_parity on the real engine RTL, for every byte, host timing and tick
// pattern. variant.vh (written by run.sh) says which of the two: PARITY 0 or 1.
//
// Spec, in ticks (8 to a bit) counted from the one on which a byte is taken (`line` idles high):
//   * start bit (low) on ticks 0..7, then 8 data bits: least significant first, or for the parity program the most
//     significant first (the host gives its bytes bit-reversed);
//   * two stop bits, or the parity bit and one stop bit: the number of ones in data and parity is even, or odd with CRC
//     inversion on;
//   * the next byte is taken on the first tick it can be, 88 ticks later at the earliest; the line is high in between.
`default_nettype none
`include "table.vh"
`include "variant.vh"
module uart_frame_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data
);
  localparam IDLE = 0, START = 1, DATA = 2, STOP = PARITY ? 4 : 3;          // state 3 of the parity program is PARITY
  (* anyconst *) wire odd;
  wire             pop, line;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;
  wire [7:0]       sh;
  wire [24:0]      pipe;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(1'b1), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd1), .crc_poly(16'h0001), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(odd),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .state(state), .c0(c0), .sh_o(sh), .dwell_o(dwell), .tx_state_o(pipe));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  reg       busy = 1'b0;
  reg [6:0] k = 7'd0;                       // ticks since the byte was taken
  reg [7:0] data = 8'd0;                    // in the order of the wire, first bit in bit 0
  integer i;
  always @(posedge clk)
    if (!rst_n) begin busy <= 1'b0; k <= 7'd0; end
    else if (tick) begin
      if (pop) begin
        busy <= 1'b1; k <= 7'd0;
        for (i = 0; i < 8; i = i + 1) data[i] <= PARITY ? tx_data[7 - i] : tx_data[i];
      end else if (busy) begin
        k <= k + 7'd1;
        if (k == 7'd87) busy <= 1'b0;
      end
    end
  wire [2:0] index = k[5:3] - 3'd1;
  wire       want  = !busy ? 1'b1 : k < 7'd8 ? 1'b0 : k < 7'd72 ? data[index] : (PARITY && k < 7'd80) ? (^data) ^ odd : 1'b1;

  wire [3:0] sent = 4'd8 - c0;              // data bits put on the line so far
  wire [7:0] out  = data & ((9'd1 << sent) - 9'd1);
  wire [7:0] back = {data[0], data[1], data[2], data[3], data[4], data[5], data[6], data[7]};
  wire [7:0] rest = PARITY ? back << sent : data >> sent;
  wire       pipe_ok = !PARITY || (pipe[24:21] == c0 && pipe[5] == ^out);   // bits left in the shift register, CRC

  always @* if (!first) begin
    // the spec
    assert (line == want);
    assert (pop == (rst_n && tick && tx_valid && !busy));
`ifndef SPEC_ONLY
    assert (state <= STOP);
    case (state)
      IDLE:    assert (!busy && dwell == 0);
      START:   assert (busy && dwell <= 7 && k == 7'd7 - dwell && c0 == 8 && sh == rest && pipe_ok);
      DATA:    assert (busy && dwell <= 7 && c0 <= 7 && k == {sent, 3'd0} + 7'd7 - dwell && sh == rest && pipe_ok);
      STOP:    assert (busy && k == 7'd87 - dwell && dwell <= (PARITY ? 7 : 15));
      default: assert (busy && dwell <= 7 && k == 7'd79 - dwell);           // PARITY
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants: a tick every clock, and a byte with an odd number of ones always offered
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h01);
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  always @* begin
    if (!first) assume (rst_n);
    assume (tick && tx_valid && tx_data == 8'h01);
    cover (busy && k == 7'd87);
  end
`endif
endmodule
