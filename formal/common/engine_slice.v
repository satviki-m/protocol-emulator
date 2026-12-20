// Vertical-slice engine: extended state machine + 8-bit TX shifter + 8-bit RX shifter + three output pins
// (line = UART TX / SPI MOSI, sck, cs_n) + one input pin (miso) + host handshakes.
// Simple (golden-style) implementation; the table is an input so the same RTL is used for any program.
// Word layout is defined in sw/compiler/smc.py.
`default_nettype none
module engine_slice #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 16
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            tick,
    input  wire [NS*W-1:0] tbl,
    input  wire            tx_valid,   // host has a byte ready
    input  wire [7:0]      tx_data,
    input  wire            miso,
    output wire            pop,        // engine consumes tx_data this cycle
    output wire            rx_push,    // engine hands rx_data to the host this cycle
    output wire [7:0]      rx_data,
    output reg             line,
    output reg             sck,
    output reg             cs_n,
    output reg  [ABITS-1:0] state,
    output reg  [3:0]      c0,
    output wire [4:0]      dwell_o,    // exposed for the proof only
    output wire [7:0]      sh_o,
    output wire [7:0]      rx_o
);
  reg [4:0] dwell_cnt;
  reg [7:0] sh;
  reg [7:0] rx;
  assign dwell_o = dwell_cnt;
  assign sh_o = sh;
  assign rx_o = rx;
  assign rx_data = rx;

  wire [W-1:0] cur = tbl[state*W +: W];
  // 0 always, 1 c0==0, 2 tx_nonempty, 3 never, 4 rx_lsb (last sampled input bit), 5 arb_lost (last sampled bit != driven line), 6..15 unused (0)
  wire [15:0] cv = {10'd0, (rx[0] ^ line), rx[0], 1'b0, tx_valid, (c0 == 4'd0), 1'b1};

  wire [AW-1:0] a0 = cur[0*AW +: AW];
  wire [AW-1:0] a1 = cur[1*AW +: AW];
  wire [AW-1:0] a2 = cur[2*AW +: AW];
  wire [ABITS-1:0] next = cv[a0[ABITS +: 4]] ? a0[ABITS-1:0] :
                          cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] : a2[ABITS-1:0];

  wire [W-1:0] nw       = tbl[next*W +: W];
  wire [1:0]   nw_ctr   = nw[3*AW +: 2];
  wire [1:0]   nw_pline = nw[3*AW+2 +: 2];
  wire [1:0]   nw_psck  = nw[3*AW+4 +: 2];
  wire [1:0]   nw_pcs   = nw[3*AW+6 +: 2];
  wire [2:0]   nw_blk   = nw[3*AW+8 +: 3];
  wire [4:0]   nw_dwell = nw[3*AW+11 +: 5];

  // Pins at reset: state 0's pin actions apply (like entering state 0); unspecified pins default to line=1, sck=0, cs_n=1.
  wire [W-1:0] w0 = tbl[0 +: W];
  wire         r_line = (w0[3*AW+2 +: 2] == 2'd1) ? 1'b0 : 1'b1;
  wire         r_sck  = (w0[3*AW+4 +: 2] == 2'd2) ? 1'b1 : 1'b0;
  wire         r_cs   = (w0[3*AW+6 +: 2] == 2'd1) ? 1'b0 : 1'b1;

  wire evaluate = tick && (dwell_cnt == 0);
  assign pop     = rst_n && evaluate && (nw_blk == 3'd1);
  assign rx_push = rst_n && evaluate && (nw_blk == 3'd5);

  initial begin
    state = 0; line = 1; sck = 0; cs_n = 1; c0 = 0; dwell_cnt = 0; sh = 0; rx = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state     <= 0;
      line      <= r_line;
      sck       <= r_sck;
      cs_n      <= r_cs;
      c0        <= 0;
      sh        <= 0;
      rx        <= 0;
      dwell_cnt <= tbl[3*AW+11 +: 5];  // dwell of state 0
    end else if (tick) begin
      if (dwell_cnt != 0) begin
        dwell_cnt <= dwell_cnt - 1'b1;
      end else begin
        state     <= next;
        dwell_cnt <= nw_dwell;
        if (nw_pline == 2'd1) line <= 1'b0; else if (nw_pline == 2'd2) line <= 1'b1;
        if (nw_psck  == 2'd1) sck  <= 1'b0; else if (nw_psck  == 2'd2) sck  <= 1'b1;
        if (nw_pcs   == 2'd1) cs_n <= 1'b0; else if (nw_pcs   == 2'd2) cs_n <= 1'b1;
        case (nw_blk)
          3'd1: sh <= tx_data;
          3'd2: begin line <= sh[0]; sh <= {1'b0, sh[7:1]}; end        // LSB first
          3'd3: begin line <= sh[7]; sh <= {sh[6:0], 1'b0}; end        // MSB first
          3'd4: rx <= {rx[6:0], miso};                                  // sample MISO
          default: ;
        endcase
        case (nw_ctr)
          2'd1: c0 <= 4'd8;
          2'd2: c0 <= c0 - 1'b1;
          2'd3: c0 <= c0 + 1'b1;
          default: ;
        endcase
      end
    end
  end
endmodule
