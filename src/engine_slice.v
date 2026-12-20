// Vertical-slice engine: extended state machine + 8-bit TX shifter + 8-bit RX shifter + three output pins
// (line = UART TX / SPI MOSI, sck, cs_n) + one input pin (miso) + host handshakes.
// Simple (golden-style) implementation; the table is an input so the same RTL is used for any program.
// Word layout is defined in sw/compiler/smc.py.
`default_nettype none
module engine_slice #(
    parameter ABITS = 2,
    parameter NS    = 1 << ABITS,
    parameter AW    = 4 + ABITS,
    parameter W     = 3 * (4 + ABITS) + 21,
    // CRC / stuffing / NRZI pipeline (used by the send_* block ops). Defaults: CAN-15. The CRC settings are fixed per engine
    // instance for now (compile-time); stuffing and NRZI are switched at run time by `stuff_en` / `nrzi_en`.
    parameter CRC_WIDTH       = 15,
    parameter [CRC_WIDTH-1:0] CRC_POLY = 15'h4599,
    parameter [CRC_WIDTH-1:0] CRC_INIT = 15'h0000,
    parameter CRC_INVERT      = 0,
    parameter STUFF_LIMIT     = 5,
    parameter STUFF_ONLY_ONES = 0
) (
    input  wire            clk,
    input  wire            rst_n,
    input  wire            tick,
    input  wire [NS*W-1:0] tbl,
    input  wire            tx_valid,   // host has a byte ready
    input  wire [7:0]      tx_data,
    input  wire            miso,
    input  wire            stuff_en,   // pipeline switches (from the engine's control register)
    input  wire            nrzi_en,
    output wire            pop,        // engine consumes tx_data this cycle
    output wire            bit_sent,   // a send_* op runs this cycle (observation point for the checks)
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
  reg [3:0] sh_count;          // bits left in sh for the send_* ops (0: the next send takes a fresh byte from the host)
  reg [7:0] rx;
  assign dwell_o = dwell_cnt;
  assign sh_o = sh;
  assign rx_o = rx;
  assign rx_data = rx;

  wire [W-1:0] cur = tbl[state*W +: W];
  // 0 always, 1 c0==0, 2 tx_nonempty, 3 never, 4 rx_lsb (last sampled input bit), 5 arb_lost (last sampled bit != driven line), 6 stuff_due (stuffer wants a stuff bit next), 7..15 unused (0)
  wire pipe_stuff_due;
  wire [15:0] cv = {9'd0, pipe_stuff_due, (rx[0] ^ line), rx[0], 1'b0, tx_valid, (c0 == 4'd0), 1'b1};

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
  wire [3:0]   nw_blk   = nw[3*AW+8 +: 4];
  wire [4:0]   nw_dwell = nw[3*AW+12 +: 5];
  wire [3:0]   nw_cval  = nw[3*AW+17 +: 4];

  // Pins at reset: state 0's pin actions apply (like entering state 0); unspecified pins default to line=1, sck=0, cs_n=1.
  wire [W-1:0] w0 = tbl[0 +: W];
  wire         r_line = (w0[3*AW+2 +: 2] == 2'd1) ? 1'b0 : 1'b1;
  wire         r_sck  = (w0[3*AW+4 +: 2] == 2'd2) ? 1'b1 : 1'b0;
  wire         r_cs   = (w0[3*AW+6 +: 2] == 2'd1) ? 1'b0 : 1'b1;

  wire evaluate = tick && (dwell_cnt == 0);

  // ---- send_* block ops: the next bit goes through CRC -> stuffing -> NRZI and sets the line pin ----
  // send_raw / send_data take the next bit from the top of the shift register; send_crc / send_stuff ignore it.
  // The bit stream is continuous: when the shift register runs dry (sh_count == 0) the next send_raw/send_data takes
  // the first bit straight from the host's next byte (and pops it), so the program never pauses between bytes.
  wire pipe_send    = evaluate && (nw_blk[3:2] == 2'b10);     // block ops 8..11
  wire sends_a_bit  = pipe_send && (nw_blk[1] == 1'b0);       // send_raw / send_data take a data bit
  wire refill       = sends_a_bit && (sh_count == 4'd0);
  wire pull_now     = evaluate && (nw_blk == 4'd1);
  wire data_bit_now = refill ? tx_data[7] : sh[7];
  wire pipe_level;
  assign bit_sent = pipe_send;
  tx_pipeline #(.CRC_WIDTH(CRC_WIDTH), .CRC_POLY(CRC_POLY), .CRC_INIT(CRC_INIT), .CRC_INVERT(CRC_INVERT),
                .STUFF_LIMIT(STUFF_LIMIT), .STUFF_ONLY_ONES(STUFF_ONLY_ONES)) pipe (
      .clk(clk), .rst_n(rst_n), .restart(pull_now), .send(pipe_send), .kind(nw_blk[1:0]), .data_bit(data_bit_now),
      .stuff_en(stuff_en), .nrzi_en(nrzi_en), .level(pipe_level), .stuff_due(pipe_stuff_due));
  assign pop     = rst_n && (pull_now || refill);
  assign rx_push = rst_n && evaluate && (nw_blk == 4'd5);

  initial begin
    state = 0; line = 1; sck = 0; cs_n = 1; c0 = 0; dwell_cnt = 0; sh = 0; sh_count = 0; rx = 0;
  end

  always @(posedge clk) begin
    if (!rst_n) begin
      state     <= 0;
      line      <= r_line;
      sck       <= r_sck;
      cs_n      <= r_cs;
      c0        <= 0;
      sh        <= 0;
      sh_count  <= 0;
      rx        <= 0;
      dwell_cnt <= tbl[3*AW+12 +: 5];  // dwell of state 0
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
          4'd1: begin sh <= tx_data; sh_count <= 4'd8; end
          4'd2: begin line <= sh[0]; sh <= {1'b0, sh[7:1]}; end        // LSB first
          4'd3: begin line <= sh[7]; sh <= {sh[6:0], 1'b0}; end        // MSB first
          4'd4: rx <= {rx[6:0], miso};                                  // sample MISO
          4'd8, 4'd9: begin                                                    // send_raw / send_data: consume a data bit
            line <= pipe_level;
            if (refill) begin sh <= {tx_data[6:0], 1'b0}; sh_count <= 4'd7; end
            else        begin sh <= {sh[6:0], 1'b0};      sh_count <= sh_count - 4'd1; end
          end
          4'd10, 4'd11: line <= pipe_level;                                    // send_crc / send_stuff: shift register untouched
          default: ;
        endcase
        case (nw_ctr)
          2'd1: c0 <= nw_cval;
          2'd2: c0 <= c0 - 1'b1;
          2'd3: c0 <= c0 + 1'b1;
          default: ;
        endcase
      end
    end
  end
endmodule
