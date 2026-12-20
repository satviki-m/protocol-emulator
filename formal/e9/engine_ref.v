// E9 stub: golden (reference) model of the extended-state-machine engine.
// Deliberately simple and unoptimized. Reads the table combinationally every cycle.
//
// State word layout (LSB first), AW = 4 + ABITS:
//   arc0 [0*AW +: AW], arc1 [1*AW +: AW], arc2 [2*AW +: AW]   each = {cond[3:0], next[ABITS-1:0]}
//   ctr_op  [3*AW +: 2]   0 none, 1 load 8, 2 dec, 3 inc
//   pin_act [3*AW+2 +: 3]
//   dwell   [3*AW+5 +: 5]
// Semantics: a state lasts dwell+1 ticks; arcs are evaluated on the last one.
// Arc2 is the default (its cond field is ignored). A self-arc re-enters the state
// (entry actions are applied again).
`default_nettype none
module engine_ref #(
    parameter ABITS = 3,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 10
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            tick,
    input  wire [13:0]     ext,
    input  wire [NS*W-1:0] tbl,
    output reg  [ABITS-1:0] state,
    output reg  [7:0]      pins,
    output reg  [3:0]      c0,
    output wire [4:0]      dwell_o   // exposed for the proof only
);
  reg [4:0] dwell_cnt;
  assign dwell_o = dwell_cnt;

  wire [W-1:0] cur = tbl[state*W +: W];
  wire [15:0]  cv  = {ext, (c0 == 4'd0), 1'b1};

  wire [AW-1:0] a0 = cur[0*AW +: AW];
  wire [AW-1:0] a1 = cur[1*AW +: AW];
  wire [AW-1:0] a2 = cur[2*AW +: AW];

  wire [ABITS-1:0] next = cv[a0[ABITS +: 4]] ? a0[ABITS-1:0] :
                          cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] : a2[ABITS-1:0];

  wire [W-1:0] nw = tbl[next*W +: W];
  wire [1:0]   nw_ctr   = nw[3*AW +: 2];
  wire [2:0]   nw_pin   = nw[3*AW+2 +: 3];
  wire [4:0]   nw_dwell = nw[3*AW+5 +: 5];

  wire [W-1:0] w0 = tbl[0 +: W];

  initial begin
    state = 0; pins = 0; c0 = 0; dwell_cnt = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state     <= 0;
      pins      <= 0;
      c0        <= 0;
      dwell_cnt <= w0[3*AW+5 +: 5];
    end else if (tick) begin
      if (dwell_cnt != 0) begin
        dwell_cnt <= dwell_cnt - 1'b1;
      end else begin
        state     <= next;
        dwell_cnt <= nw_dwell;
        pins      <= {5'd0, nw_pin};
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
