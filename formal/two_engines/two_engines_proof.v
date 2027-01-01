// Proof that one engine cannot disturb the other. Two copies of the whole chip, A and B (src/project.v: the register
// map, the pin matrix, the transmit gate and the wiring between them; stand-ins in stubs.v for the host link, the
// detector and the SRAM), run side by side.
//
// Engine WHO is the one watched, OTHER the other one. The copies get:
//   - the same pins from outside, and the same reset;
//   - the same host register operations, except that in any clock both copies may instead do operations that only
//     concern OTHER, each its own: writes to OTHER's registers, transmit queue, table and FIFO clear (while SEL does
//     not pick WHO), and any read but a pop of WHO's receive queue;
//   - in each copy, an enabled OTHER drives none of WHO's pins (its output pins are not WHO's output, input or select
//     pins). Sharing a pin on purpose is a connection between the engines, not a disturbance.
// Engine OTHER itself is removed from both copies (run.sh): its outputs are free, different in the two copies. So the
// result holds whatever OTHER does, whatever its program, settings and data.
//
// Engine WHO is kept once, in copy A; copy B's engine WHO is removed and B is given A's engine's outputs. The proof
// shows that in every clock copy B would give its engine WHO exactly what A gives it: every setting, reset, enable,
// queue strobe and pin; the byte for the transmit queue in the clocks it is pushed, the table word in the clocks it is
// written (in the other clocks the engine does not look at them: src/byte_fifo.v, src/sram_fifo.v, src/table_mem.v).
// An engine is a deterministic circuit, so a second copy fed the same would do exactly what the first does: taking
// A's engine's outputs for B's loses nothing.
// And then, in every clock: every pin WHO drives is the same at the pads of A and B, and so is everything the host reads
// about WHO (all registers while SEL picks WHO, and WHO's bit of STATUS).
// A pin that reads back what the chip drives (P11..P18 with the output on) is modelled: the pad is the chip's value
// while its output is on, else the outside value. Both copies power up the same (run.sh: every flip-flop at 0).
`default_nettype none
`ifndef WHO
`define WHO 1
`endif
module two_engines_proof (
    input wire       clk,
    input wire       rst_n,
    input wire [7:0] ui_in,
    input wire [7:0] uio_ext        // what the outside world puts on P11..P18 while the chip does not drive them
);
  localparam integer WHO = `WHO, OTHER = 1 - `WHO;

  wire [7:0] a_uo, b_uo, a_uio_out, b_uio_out, a_uio_oe, b_uio_oe;
  wire [7:0] a_uio_in = (a_uio_oe & a_uio_out) | (~a_uio_oe & uio_ext);
  wire [7:0] b_uio_in = (b_uio_oe & b_uio_out) | (~b_uio_oe & uio_ext);
  tt_um_protocol_emulator A (.ui_in(ui_in), .uo_out(a_uo), .uio_in(a_uio_in), .uio_out(a_uio_out), .uio_oe(a_uio_oe),
                             .ena(1'b1), .clk(clk), .rst_n(rst_n));
  tt_um_protocol_emulator B (.ui_in(ui_in), .uo_out(b_uo), .uio_in(b_uio_in), .uio_out(b_uio_out), .uio_oe(b_uio_oe),
                             .ena(1'b1), .clk(clk), .rst_n(rst_n));

  // ---- probes, connected in run.sh ----
  // the host operations and the register state that is shared or WHO's
  (* keep *) wire [6:0]  a_addr, b_addr;
  (* keep *) wire [7:0]  a_wdata, b_wdata, a_rdata, b_rdata, a_sel, b_sel;
  (* keep *) wire        a_wr, b_wr, a_rd, b_rd, a_load, b_load;
  (* keep *) wire [55:0] a_staging, b_staging;
  (* keep *) wire [4:0]  a_tbl_state, b_tbl_state;
  (* keep *) wire [1:0]  a_rx_had, b_rx_had, a_rst_sync, b_rst_sync;
  // pin settings: WHO's output pins (line, sck, cs_n), input pins and select pin, OTHER's output pins; the engines'
  // run signals (OTHER's is free)
  (* keep *) wire [4:0]  a_w0, a_w1, a_w2, a_wi, a_wj, a_ws, a_o0, a_o1, a_o2;
  (* keep *) wire [4:0]  b_w0, b_w1, b_w2, b_wi, b_wj, b_ws, b_o0, b_o1, b_o2;
  (* keep *) wire [1:0]  a_active, b_active;
  (* keep *) wire        a_od, b_od;           // WHO's open drain setting (it goes to the pins, not to the engine)
  // what A and B give their engine WHO (in B it goes nowhere)
  (* keep *) wire        a_i_rst_n, b_i_rst_n, a_i_enable, b_i_enable, a_i_stuff_en, b_i_stuff_en, a_i_nrzi_en, b_i_nrzi_en;
  (* keep *) wire        a_i_resync_en, b_i_resync_en, a_i_half, b_i_half, a_i_pulse_rx, b_i_pulse_rx;
  (* keep *) wire [4:0]  a_i_stuff_cfg, b_i_stuff_cfg;
  (* keep *) wire [53:0] a_i_crc_cfg, b_i_crc_cfg;
  (* keep *) wire [15:0] a_i_period, b_i_period, a_i_match_cfg, b_i_match_cfg;
  (* keep *) wire [7:0]  a_i_pulse_long, b_i_pulse_long, a_i_pulse_timeout, b_i_pulse_timeout;
  (* keep *) wire        a_i_tbl_we, b_i_tbl_we, a_i_tx_push, b_i_tx_push, a_i_rx_pop, b_i_rx_pop, a_i_fifo_clear, b_i_fifo_clear;
  (* keep *) wire [4:0]  a_i_tbl_waddr, b_i_tbl_waddr;
  (* keep *) wire [50:0] a_i_tbl_wdata, b_i_tbl_wdata;
  (* keep *) wire [7:0]  a_i_tx_byte, b_i_tx_byte;
  (* keep *) wire [3:0]  a_i_irq_level, b_i_irq_level;
  (* keep *) wire        a_i_pin_in, b_i_pin_in, a_i_pin_in2, b_i_pin_in2, a_i_deselect, b_i_deselect;

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  // ---- which host operations concern OTHER only ----
  function per_engine(input [6:0] ad);        // a register, queue or command of the engine SEL picks
    per_engine = ad == 7'h03 || ad == 7'h04 || ad == 7'h05 || ad == 7'h0D || (ad >= 7'h0E && ad <= 7'h12) ||
                 ad == 7'h15 || ad == 7'h17 || (ad >= 7'h18 && ad <= 7'h27);
  endfunction
  wire a_others = (!a_wr || (a_sel != WHO && per_engine(a_addr))) && (!a_rd || !(a_sel == WHO && a_addr == 7'h13));
  wire b_others = (!b_wr || (b_sel != WHO && per_engine(b_addr))) && (!b_rd || !(b_sel == WHO && b_addr == 7'h13));
  wire same_op  = a_addr == b_addr && a_wdata == b_wdata && a_wr == b_wr && a_rd == b_rd;
  always @* begin
    assume (same_op || (a_others && b_others));
    assume (a_load == b_load);
  end

  // ---- OTHER keeps off WHO's pins ----
  function hits(input [4:0] q, input [4:0] p0, p1, p2, p3, p4, p5);   // OTHER's pin q is a real pin and one of WHO's
    hits = q >= 5'd5 && q <= 5'd18 && (q == p0 || q == p1 || q == p2 || q == p3 || q == p4 || q == p5);
  endfunction
  always @* begin
    assume (!a_active[OTHER] || (!hits(a_o0, a_w0, a_w1, a_w2, a_wi, a_wj, a_ws) && !hits(a_o1, a_w0, a_w1, a_w2, a_wi, a_wj, a_ws)
                                 && !hits(a_o2, a_w0, a_w1, a_w2, a_wi, a_wj, a_ws)));
    assume (!b_active[OTHER] || (!hits(b_o0, b_w0, b_w1, b_w2, b_wi, b_wj, b_ws) && !hits(b_o1, b_w0, b_w1, b_w2, b_wi, b_wj, b_ws)
                                 && !hits(b_o2, b_w0, b_w1, b_w2, b_wi, b_wj, b_ws)));
  end

  // ---- the claim ----
  wire [18:0] a_pad_oe = {a_uio_oe, 6'h3F, 5'd0}, b_pad_oe = {b_uio_oe, 6'h3F, 5'd0};   // P5..P10 always drive
  wire [18:0] a_pad    = {a_uio_out, a_uo[7:2], 5'd0}, b_pad = {b_uio_out, b_uo[7:2], 5'd0};
  integer p;
  always @(posedge clk) if (!first) begin
    // B gives its engine WHO what A gives it
    assert (a_i_rst_n == b_i_rst_n && a_i_enable == b_i_enable && a_i_stuff_en == b_i_stuff_en && a_i_nrzi_en == b_i_nrzi_en);
    assert (a_i_resync_en == b_i_resync_en && a_i_half == b_i_half && a_i_pulse_rx == b_i_pulse_rx);
    assert (a_i_stuff_cfg == b_i_stuff_cfg && a_i_crc_cfg == b_i_crc_cfg && a_i_period == b_i_period);
    assert (a_i_match_cfg == b_i_match_cfg && a_i_pulse_long == b_i_pulse_long && a_i_pulse_timeout == b_i_pulse_timeout);
    assert (a_i_irq_level == b_i_irq_level);
    assert (a_i_tbl_we == b_i_tbl_we && a_i_tx_push == b_i_tx_push && a_i_rx_pop == b_i_rx_pop && a_i_fifo_clear == b_i_fifo_clear);
    // (no bare probe as a condition: proc would make it an alias that connect -set then cuts)
    assert (!a_i_tx_push || a_i_tx_byte == b_i_tx_byte);
    assert (!a_i_tbl_we || (a_i_tbl_waddr == b_i_tbl_waddr && a_i_tbl_wdata == b_i_tbl_wdata));
    assert (a_i_pin_in == b_i_pin_in && a_i_pin_in2 == b_i_pin_in2 && a_i_deselect == b_i_deselect);
    // the pads of every pin WHO's enabled outputs select
    for (p = 5; p <= 18; p = p + 1)
      assert (!(a_active[WHO] && (a_w0 == p || a_w1 == p || a_w2 == p)) ||
              (a_pad_oe[p] == b_pad_oe[p] && (!a_pad_oe[p] || a_pad[p] == b_pad[p])));
    // what the host reads
    assert (!(same_op && a_sel == WHO && a_addr != 7'h01) || a_rdata == b_rdata);
    assert (!(same_op && a_addr == 7'h01) || a_rdata[WHO] == b_rdata[WHO]);
  end

`ifndef SPEC_ONLY
  // induction invariants: the register state that is shared or WHO's is the same in both copies
  always @(posedge clk) if (!first) begin
    assert (a_rst_sync == b_rst_sync && a_sel == b_sel && a_staging == b_staging && a_tbl_state == b_tbl_state);
    assert (a_rx_had[WHO] == b_rx_had[WHO] && a_od == b_od);
    assert (a_w0 == b_w0 && a_w1 == b_w1 && a_w2 == b_w2 && a_wi == b_wi && a_wj == b_wj && a_ws == b_ws);
  end
`endif

`ifdef COVER
  // not vacuous: the copies differ in what OTHER does while WHO runs, and WHO's pad is driven low
  always @* if (!first) cover (a_active[OTHER] != b_active[OTHER] && a_active[WHO] && a_w0 == 5'd11 && !a_uio_out[0]
                               && a_uio_oe[0]);
`endif
endmodule
