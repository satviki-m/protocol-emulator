// Proof: what the engine hands to the host is what the receive rules say, for ANY program table and ANY input.
//
// The table is a free constant and every input is free, so this covers all programs, not just the CAN and USB ones.
// The reference receiver below is written from the protocol rules (NRZI, bit stuffing, CRC) and only looks at the
// engine's outputs: `dwell_o` and `state` tell it which block operation was just executed. It must agree with the
// engine on the received byte, the stuff error, the CRC, every byte pushed to the host and the bit count in c0.
// rx_pipeline is separately proved to undo tx_pipeline (formal/blocks/frame_proof.v).
`default_nettype none
module rx_engine_proof #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 24
) (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire tx_valid,
    input wire [7:0] tx_data,
    input wire miso,
    input wire miso2,
    input wire resync_en
);
  // any program and any settings, constant while running
  (* anyconst *) wire [NS*W-1:0] tbl;
  (* anyconst *) wire        stuff_en, only_ones, nrzi_en, crc_invert;
  (* anyconst *) wire [3:0]  limit;
  (* anyconst *) wire [4:0]  width;
  (* anyconst *) wire [15:0] poly, init, residue;

  wire            pop, bit_sent, rx_push, line, sck, cs_n;
  wire [7:0]      rx_data, sh_o, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]      c0, c1;
  wire [4:0]      dwell_o;
  wire [22:0]     rx_state_o;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(tbl), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(miso2),
      .stuff_en(stuff_en), .nrzi_en(nrzi_en), .stuff_limit(limit), .stuff_only_ones(only_ones), .resync_en(resync_en),
      .crc_width(width), .crc_poly(poly), .crc_init(init), .crc_residue(residue), .crc_invert(crc_invert),
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .bit_sent(bit_sent), .rx_push(rx_push), .rx_data(rx_data), .line(line), .sck(sck), .cs_n(cs_n),
      .state(state), .c0(c0), .c1(c1), .dwell_o(dwell_o), .sh_o(sh_o), .rx_o(rx_o), .rx_state_o(rx_state_o));

  // ---- which block operation ran in the previous cycle? The one of the state the engine is in now. ----
  reg f_past = 1'b0;
  reg f_executed = 1'b0;          // an operation ran at the previous clock edge...
  reg f_level;                    // ...and this was the input level it saw
  always @(posedge clk) begin
    f_past     <= 1'b1;
    f_executed <= rst_n && tick && dwell_o == 0;
    f_level    <= miso;
  end
  wire       executed = f_executed;
  wire [W-1:0] word   = tbl[state*W +: W];
  wire [3:0] op       = executed ? word[3*AW+8 +: 4] : 4'd0;
  wire [1:0] ctr      = word[3*AW +: 2];
  wire       level    = f_level;

  // ---- reference receiver ----
  wire [15:0] mask = 16'hFFFF >> (5'd16 - width);
  reg        r_prev, r_last, r_err;
  reg [3:0]  r_run;
  reg [15:0] r_crc;
  reg [7:0]  r_byte;

  wire is_recv = (op == 4'd12) || (op == 4'd13);
  wire bit_in  = nrzi_en ? (level == r_prev) : level;            // NRZI: no change means 1
  wire is_stuff = stuff_en && (r_run >= limit);                   // this wire bit is a stuff bit
  wire data    = is_recv && !is_stuff;
  wire bad     = is_recv && is_stuff && (bit_in != (only_ones ? 1'b0 : !r_last));
  wire count   = is_recv && stuff_en;

  wire        n_prev = (op == 4'd14) ? 1'b1 : is_recv ? level : r_prev;
  wire        n_last = (op == 4'd14) ? 1'b0 : count ? bit_in : r_last;
  wire [3:0]  n_run  = (op == 4'd14) ? 4'd0 : !count ? r_run :
                       only_ones ? (bit_in ? r_run + 4'd1 : 4'd0) : (bit_in == r_last ? r_run + 4'd1 : 4'd1);
  wire        n_err  = (op == 4'd14) ? 1'b0 : (r_err || bad);
  wire        feed   = r_crc[width - 5'd1] ^ bit_in;
  wire [15:0] n_crc  = (op == 4'd14) ? (init & mask) :
                       (op == 4'd13 && data) ? (({r_crc[14:0], 1'b0} ^ (feed ? poly : 16'd0)) & mask) : r_crc;
  wire [7:0]  n_byte = data ? {r_byte[6:0], bit_in} : (op == 4'd4) ? {r_byte[6:0], level} : r_byte;

  always @(posedge clk) begin
    if (!rst_n) begin
      r_prev <= 1'b1; r_last <= 1'b0; r_err <= 1'b0; r_run <= 4'd0; r_crc <= init & mask; r_byte <= 8'd0;
    end else begin
      r_prev <= n_prev; r_last <= n_last; r_err <= n_err; r_run <= n_run; r_crc <= n_crc; r_byte <= n_byte;
    end
  end

  // ---- properties ----
  always @(*) assume (width >= 5'd1 && width <= 5'd16);
  initial assume (!rst_n);
  always @(posedge clk) begin
    if (f_past && $past(rst_n)) begin
      // the engine's receive state is the reference's
      assert (rx_o == n_byte);
      assert (rx_state_o == {n_err, n_crc, n_run, n_last, n_prev});
      // exactly the push operations deliver a byte, and it is the right one
      assert ($past(rx_push) == (op == 4'd5 || op == 4'd6 || op == 4'd7 || op == 4'd15));
      if (op == 4'd5)  assert ($past(rx_data) == n_byte);
      if (op == 4'd6)  assert ($past(rx_data) == {4'd0, $past(c0)});
      if (op == 4'd15) assert ($past(rx_data) == {6'd0, n_err, n_crc == (residue & mask)});
      // in a receive state `c0--` counts data bits only
      if (is_recv && ctr == 2'd2) assert (c0 == $past(c0) - {3'd0, data});
    end
    if (f_past && !$past(rst_n))
      assert (rx_o == 8'd0 && rx_state_o == {1'b0, init & mask, 4'd0, 1'b0, 1'b1});
  end

`ifdef COVER
  // not vacuous: a stuff bit gets dropped, a stuffing error is reported, and a good CRC is reported after data bits
  reg saw_data = 1'b0;
  always @(posedge clk) begin
    if (!rst_n || op == 4'd14) saw_data <= 1'b0; else if (op == 4'd13 && data) saw_data <= 1'b1;
    cover (rst_n && is_recv && is_stuff && !bad);
    cover (rst_n && op == 4'd15 && n_err);
    cover (rst_n && op == 4'd15 && saw_data && width == 5'd15 && poly == 16'h4599 && n_crc == (residue & mask));
  end
`endif
endmodule
