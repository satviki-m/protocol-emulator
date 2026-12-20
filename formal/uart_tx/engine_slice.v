// Vertical-slice engine: extended state machine + 8-bit shifter + TX FIFO handshake + one line pin.
// Simple (golden-style) implementation; the table is an input so the same RTL is used for any program.
// Word layout is defined in sw/compiler/smc.py.
`default_nettype none
module engine_slice #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 13
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            tick,
    input  wire [NS*W-1:0] tbl,
    input  wire            tx_valid,   // host has a byte ready
    input  wire [7:0]      tx_data,
    output wire            pop,        // engine consumes tx_data this cycle
    output reg             line,
    output reg  [ABITS-1:0] state,
    output reg  [3:0]      c0,
    output wire [4:0]      dwell_o,  // exposed for the proof only
    output wire [7:0]      sh_o
);
  reg [4:0] dwell_cnt;
  reg [7:0] sh;
  assign dwell_o = dwell_cnt;
  assign sh_o = sh;

  wire [W-1:0] cur = tbl[state*W +: W];
  // 0 always, 1 c0==0, 2 tx_nonempty, 3 never, 4..15 unused (0)
  wire [15:0] cv = {12'd0, 1'b0, tx_valid, (c0 == 4'd0), 1'b1};

  wire [AW-1:0] a0 = cur[0*AW +: AW];
  wire [AW-1:0] a1 = cur[1*AW +: AW];
  wire [AW-1:0] a2 = cur[2*AW +: AW];
  wire [ABITS-1:0] next = cv[a0[ABITS +: 4]] ? a0[ABITS-1:0] :
                          cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] : a2[ABITS-1:0];

  wire [W-1:0] nw       = tbl[next*W +: W];
  wire [1:0]   nw_ctr   = nw[3*AW +: 2];
  wire [2:0]   nw_pin   = nw[3*AW+2 +: 3];
  wire [2:0]   nw_blk   = nw[3*AW+5 +: 3];
  wire [4:0]   nw_dwell = nw[3*AW+8 +: 5];

  wire evaluate = tick && (dwell_cnt == 0);
  assign pop = rst_n && evaluate && (nw_blk == 3'd1);

  initial begin
    state = 0; line = 1; c0 = 0; dwell_cnt = 0; sh = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state     <= 0;
      line      <= 1'b1;               // idle high
      c0        <= 0;
      sh        <= 0;
      dwell_cnt <= tbl[3*AW+8 +: 5];   // dwell of state 0
    end else if (tick) begin
      if (dwell_cnt != 0) begin
        dwell_cnt <= dwell_cnt - 1'b1;
      end else begin
        state     <= next;
        dwell_cnt <= nw_dwell;
        case (nw_pin)
          3'd1: line <= 1'b0;
          3'd2: line <= 1'b1;
          default: ;
        endcase
        case (nw_blk)
          3'd1: sh <= tx_data;
          3'd2: begin line <= sh[0]; sh <= {1'b0, sh[7:1]}; end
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
