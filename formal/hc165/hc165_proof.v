// Program-level proof: the shift-register input chain (programs/hc165_rx.sm) on the real engine RTL, for every host
// timing, every input waveform and every tick pattern.
//
// Spec, at the pins (`line` = SH/LD, `sck` = shift clock):
//   * a host byte's low 4 bits are the number N of chips (0 means 16); it is taken only between readings
//   * the load pulse (line low) lasts exactly 4 ticks
//   * then N result bytes, each after exactly 8 rising clock edges; bit 7 is the first. Each bit is the input as it was
//     on the tick two ticks before its rising edge
`default_nettype none
`include "table.vh"
module hc165_proof (
    input wire       clk,
    input wire       rst_n,
    input wire       tick,
    input wire       tx_valid,
    input wire [7:0] tx_data,
    input wire       miso
);
  localparam IDLE = 0, PULL = 1, LOAD = 2, REL = 3, SMP = 4, CLK = 5, PUSH = 6;
  wire             pop, line, sck, rx_push;
  wire [7:0]       rx_data, rx, sh;
  wire [ABITS-1:0] state;
  wire [3:0]       c0, c1;
  wire [4:0]       dwell;

  engine_slice #(.ABITS(ABITS)) dut (
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(tx_valid), .tx_data(tx_data), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b0), .nrzi_en(1'b0), .resync_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .pulse_long(8'd255), .pulse_timeout(8'd255), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .pop(pop), .line(line), .sck(sck), .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .c1(c1), .rx_o(rx),
      .sh_o(sh), .dwell_o(dwell));

  initial assume (!rst_n);
  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  reg in_reset = 1'b1;              // the reset pins are on the outputs from the first clock edge in reset
  always @(posedge clk) in_reset <= !rst_n;

  reg [2:0] hist = 3'd0;            // the input on the last three ticks, newest in bit 0
  reg [4:0] left = 5'd0;            // result bytes still to come; 0 between readings
  reg [3:0] nbit = 4'd0;            // rising edges of the current byte
  reg [7:0] shift = 8'd0;
  reg       sck_q = 1'b0, line_q = 1'b1;
  reg [2:0] low = 3'd0;             // ticks of the load pulse so far
  wire rise = sck && !sck_q;
  wire [3:0] edges = nbit + {3'd0, rise};
  wire [7:0] shift_now = rise ? {shift[6:0], hist[2]} : shift;
  wire [4:0] chips = tx_data[3:0] == 0 ? 5'd16 : {1'b0, tx_data[3:0]};
  always @(posedge clk) begin
    sck_q <= sck; line_q <= line;
    if (tick) hist <= {hist[1:0], miso};
    if (!rst_n) begin left <= 5'd0; nbit <= 4'd0; shift <= 8'd0; sck_q <= 1'b0; line_q <= 1'b1; low <= 3'd0; end
    else begin
      shift <= shift_now;
      nbit <= rx_push ? 4'd0 : edges;
      if (pop) left <= chips; else if (rx_push) left <= left - 5'd1;
      if (line) low <= 3'd0; else if (tick && low != 3'd7) low <= low + 3'd1;
    end
  end
  // (the tick that ends the pulse is counted by the edge itself)

  wire [8:0] mask_done = (9'd1 << edges) - 9'd1;                 // the bits clocked so far
  wire [8:0] mask_smp  = (9'd2 << edges) - 9'd1;                 // and the one just sampled
  wire       sample    = dwell == 1 ? hist[0] : hist[1];
  wire [4:0] wanted    = sh[3:0] == 0 ? 5'd16 : {1'b0, sh[3:0]};

  always @* if (!first && !in_reset) begin
    // the spec
    if (pop) assert (rst_n && tick && tx_valid && left == 0);
    if (rst_n && line && !line_q) assert (low == 4);
    if (rx_push) assert (left != 0 && edges == 8 && rx_data == shift_now);
    if (left == 0) assert (!sck || state == PUSH);
`ifndef SPEC_ONLY
    assert (left <= 16);
    case (state)
      IDLE:    assert (left == 0 && nbit == 0 && line && !sck && dwell == 0);
      PULL:    assert (left == wanted && nbit == 0 && line && !sck && dwell == 0);
      LOAD:    assert (left != 0 && nbit == 0 && !line && !sck && c1 == left[3:0] && dwell <= 3 && low == 3'd3 - dwell[2:0]);
      REL:     assert (left != 0 && nbit == 0 && line && !sck && c0 == 8 && c1 == left[3:0] && dwell <= 3);
      SMP:     assert (left != 0 && !rise && !sck && line && nbit <= 7 && c0 == 4'd7 - nbit && c1 == left[3:0] && dwell <= 1
                       && ({1'b0, rx} & mask_smp) == ({shift, sample} & mask_smp));
      CLK:     assert (left != 0 && sck && line && edges >= 1 && edges <= 8 && c0 == 4'd8 - edges && c1 == left[3:0] && dwell <= 1
                       && ({1'b0, rx} & mask_done) == ({1'b0, shift_now} & mask_done));
      PUSH:    assert (nbit == 0 && !rise && sck && line && c0 == 8 && c1 == left[3:0] && left <= 15 && dwell == 0);
      default: assert (0);
    endcase
`endif
  end

`ifdef SPEC_ONLY
  // for the mutants, fixed inputs: a tick every clock, "2 chips" always offered, an input that changes every 3 clocks
  reg [2:0] cyc = 3'd0;
  always @(posedge clk) cyc <= cyc == 3'd5 ? 3'd0 : cyc + 3'd1;
  always @* begin
    assume (tick && tx_valid && tx_data == 8'h02 && miso == (cyc < 3'd3));
    if (!first) assume (rst_n);
  end
`endif

`ifdef COVER
  always @* begin
    if (!first) assume (rst_n);
    assume (tick && tx_valid && tx_data == 8'h01);
    cover (rx_push);
  end
`endif
endmodule
