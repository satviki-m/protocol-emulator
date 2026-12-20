// E9 stub: "optimized" engine. Same behaviour as engine_ref, different structure:
//  - one-hot state register
//  - state word held in a register (loaded on entry) instead of a table read every cycle
//  - up-counting dwell compared against the registered dwell field
// Relies on the table being stable while the engine runs (README property P8).
`default_nettype none
module engine_opt #(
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
    output wire [ABITS-1:0] state,
    output reg  [7:0]      pins,
    output reg  [3:0]      c0,
    // exposed for the proof only
    output wire [W-1:0]    word_o,
    output wire [NS-1:0]   oh_o,
    output wire [4:0]      up_o
);
  reg [NS-1:0] oh;
  reg [W-1:0]  word;
  reg [4:0]    up;

  assign word_o = word;
  assign oh_o   = oh;
  assign up_o   = up;

  // one-hot -> binary
  reg [ABITS-1:0] enc;
  integer i;
  always @* begin
    enc = 0;
    for (i = 0; i < NS; i = i + 1)
      if (oh[i]) enc = enc | i[ABITS-1:0];
  end
  assign state = enc;

  wire [15:0] cv = {ext, (c0 == 4'd0), 1'b1};
  wire [AW-1:0] a0 = word[0*AW +: AW];
  wire [AW-1:0] a1 = word[1*AW +: AW];
  wire [AW-1:0] a2 = word[2*AW +: AW];
  wire [ABITS-1:0] next = cv[a0[ABITS +: 4]] ? a0[ABITS-1:0] :
                          cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] : a2[ABITS-1:0];

  wire [W-1:0] nw = tbl[next*W +: W];
  wire [4:0] cur_dwell = word[3*AW+5 +: 5];

  initial begin
    oh = 1; word = 0; up = 0; pins = 0; c0 = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      oh   <= 1;
      word <= tbl[0 +: W];
      up   <= 0;
      pins <= 0;
      c0   <= 0;
    end else if (tick) begin
      if (up != cur_dwell) begin
        up <= up + 1'b1;
      end else begin
        oh   <= 1 << next;
        word <= nw;
        up   <= 0;
        pins <= {5'd0, nw[3*AW+2 +: 3]};
        case (nw[3*AW +: 2])
          2'd1: c0 <= 4'd8;
          2'd2: c0 <= c0 - 1'b1;
          2'd3: c0 <= c0 + 1'b1;
          default: ;
        endcase
      end
    end
  end
endmodule
