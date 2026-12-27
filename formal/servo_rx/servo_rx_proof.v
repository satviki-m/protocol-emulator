// Program-level proof: the pulse width input (programs/servo_rx.sm) on the real engine RTL, for every input waveform and
// every tick pattern, assuming only that each level lasts at least 3 ticks.
//
// Spec: once the input has been seen low, every high pulse gives exactly one result byte, its length in ticks (stopping at
// 255), before the next pulse starts. Nothing else is ever pushed.
`default_nettype none
`include "table.vh"
module servo_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso
);
  localparam SYNC = 0, LOW = 1, HIGH = 2, END = 3, PUSH = 4;
  wire             rx_push;
  wire [7:0]       rx_data, rx;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell;                            // every state of this program has dwell 0

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .rx_o(rx), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;

  // ticks between edges of the input, counted as the specification counts a width (it stops at 255)
  reg       prev = 1'b1;            // the input one clock ago
  reg       had_edge = 1'b0;
  reg [7:0] t = 8'd0;               // ticks since the last edge
  reg [7:0] lastw = 8'd0;           // the length of the level that ended last
  wire      edge_now = miso != prev;
  wire      rise = edge_now && miso, fall = edge_now && !miso;
  wire [7:0] t_next = (tick && t != 8'hFF) ? t + 8'd1 : t;
  always @(posedge clk) begin
    prev <= miso;
    if (!rst_n) begin t <= 8'd0; lastw <= 8'd0; had_edge <= 1'b0; end
    else if (edge_now) begin lastw <= t_next; t <= 8'd0; had_edge <= 1'b1; end
    else t <= t_next;
  end
  // assumption: after the first edge, each level lasts at least 3 ticks
  always @* if (!first && rst_n && edge_now && had_edge) assume (t_next >= 8'd3);

  // engine registers, for the induction invariants (connected in run.sh)
  wire       s_q;
  wire [7:0] s_t, s_w;

  reg       armed = 1'b0;           // the input has been seen low on a tick
  reg       measuring = 1'b0;       // inside a pulse that must be reported
  reg       pending = 1'b0;         // a pulse has ended and its byte is due
  reg [7:0] val = 8'd0;
  always @(posedge clk)
    if (!rst_n) begin armed <= 1'b0; measuring <= 1'b0; pending <= 1'b0; end
    else begin
      if (tick && !miso) armed <= 1'b1;
      if (rise && armed) measuring <= 1'b1;
      if (fall && measuring) begin measuring <= 1'b0; pending <= 1'b1; val <= t_next; end
      if (rx_push) pending <= 1'b0;
    end

  always @* if (!first) begin
    // the spec
    if (rx_push) assert (pending && rx_data == val);
    if (rst_n && rise && armed) assert (!pending);
`ifndef SPEC_ONLY
    assert (s_q == prev && s_t == t && s_w == lastw && dwell == 0);
    if (measuring) assert (had_edge);
    case (state)
      SYNC:    assert (!armed && !measuring && !pending);
      LOW:     assert (armed && !pending && measuring == prev && (!prev || t == 0));
      HIGH:    assert (armed && had_edge && (prev ? measuring && !pending : !measuring && pending && t == 0 && val == lastw));
      END:     assert (armed && had_edge && !prev && !measuring && pending && val == lastw && t <= 1);
      PUSH:    assert (armed && had_edge && !prev && !measuring && !pending && t <= 2);
      default: assert (0);
    endcase
`endif
  end

`ifdef COVER
  always @* begin
    if (!first) assume (rst_n);
    cover (rx_push && val == 8'd5);
  end
`endif
endmodule
