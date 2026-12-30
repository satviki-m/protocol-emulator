// Proof: host_regs is the register map in its header, for any bus traffic. Reference: two sets of registers written
// from that table (engine 0 and engine 1), with every output and every read compared. Includes the host safety rule:
// a table word is written only while the addressed engine is disabled.
`default_nettype none
module regs_proof (
    input wire        clk,
    input wire        rst_n,
    input wire [6:0]  addr,
    input wire [6:0]  raddr,
    input wire [7:0]  wdata,
    input wire        wr_pulse,
    input wire        rd_pulse,
    input wire [1:0]  busy,
    input wire [15:0] rx_head,
    input wire [9:0]  fifo_flags,
    input wire [50:0] auto_report
);
  wire [7:0]   rdata, tx_byte;
  wire [1:0]   enable, stuff_en, nrzi_en, open_drain, resync_en, tbl_we, tx_push, rx_pop, fifo_clear;
  wire [31:0]  period;
  wire [7:0]   irq_level;
  wire [9:0]   stuff_cfg;
  wire [107:0] crc_cfg;
  wire [29:0]  out_pin;
  wire [19:0]  in_pin;
  wire [9:0]   select_pin;
  wire [15:0]  pulse_long, pulse_timeout;
  wire [1:0]   pulse_rx, half;
  wire [31:0]  match_cfg;
  wire [4:0]   tbl_waddr;
  wire [50:0]  tbl_wdata;
  host_regs #(.N(2), .AB(5), .W(51)) dut (
      .clk(clk), .rst_n(rst_n), .addr(addr), .raddr(raddr), .wdata(wdata), .wr_pulse(wr_pulse), .rd_pulse(rd_pulse), .rdata(rdata),
      .enable(enable), .stuff_en(stuff_en), .nrzi_en(nrzi_en), .open_drain(open_drain), .resync_en(resync_en),
      .period(period), .irq_level(irq_level), .stuff_cfg(stuff_cfg), .crc_cfg(crc_cfg),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(pulse_rx), .half(half), .match_cfg(match_cfg), .out_pin(out_pin), .in_pin(in_pin), .select_pin(select_pin),
      .tbl_we(tbl_we), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata), .tx_push(tx_push), .rx_pop(rx_pop),
      .fifo_clear(fifo_clear), .tx_byte(tx_byte), .busy(busy), .rx_head(rx_head), .fifo_flags(fifo_flags),
      .auto_report(auto_report));
  (* keep *) wire [55:0] p_staging;                     // connected in the script: induction needs the hidden bits
  (* keep *) wire [7:0]  p_sel;

  reg [7:0]  sel;
  reg [4:0]  tstate;
  reg [55:0] stage;
  // per engine
  reg [4:0]  ctrl [0:1], pline [0:1], psck [0:1], pcs [0:1], pin1 [0:1], pin2 [0:1], psel [0:1], stf [0:1], width [0:1];
  reg [15:0] per [0:1], poly [0:1], init [0:1], resid [0:1];
  reg [3:0]  irq [0:1];
  reg        inv [0:1];
  reg [7:0]  plong [0:1], ptime [0:1];
  reg  [1:0] pmode [0:1];
  reg [7:0]  mval [0:1], mmask [0:1];

  wire ok = sel < 8'd2;
  wire g = sel[0];
  integer e, b;
  always @(posedge clk) begin
    if (!rst_n) begin
      sel <= 0; tstate <= 0; stage <= 0;
      for (e = 0; e < 2; e = e + 1) begin
        ctrl[e] <= 0; per[e] <= 1; irq[e] <= 1;
        plong[e] <= 8'hFF; ptime[e] <= 8'hFF; pmode[e] <= 2'b00;
        mval[e] <= 8'h00; mmask[e] <= 8'hFF;
        pline[e] <= 31; psck[e] <= 31; pcs[e] <= 31; pin1[e] <= 31; pin2[e] <= 31; psel[e] <= 31;
      end
      stf[0] <= 5'h05;  width[0] <= 15; poly[0] <= 16'h4599; init[0] <= 0;       resid[0] <= 0;        inv[0] <= 0;  // CAN
      stf[1] <= 5'h16;  width[1] <= 5;  poly[1] <= 16'h0005; init[1] <= 16'h001F; resid[1] <= 16'h000C; inv[1] <= 1; // USB
    end else if (wr_pulse) begin
      if (addr == 7'h02) sel <= wdata;
      if (addr == 7'h06) tstate <= wdata[4:0];
      for (b = 0; b < 6; b = b + 1) if (addr == 7'h07 + b) stage[8*b +: 8] <= wdata;
      if (addr == 7'h16) stage[55:48] <= wdata;
      if (ok) begin
        if (addr == 7'h03) ctrl[g] <= wdata[4:0];
        if (addr == 7'h04) per[g][7:0] <= wdata;
        if (addr == 7'h05) per[g][15:8] <= wdata;
        if (addr == 7'h0E) pline[g] <= wdata[4:0];
        if (addr == 7'h0F) psck[g] <= wdata[4:0];
        if (addr == 7'h10) pcs[g] <= wdata[4:0];
        if (addr == 7'h11) pin1[g] <= wdata[4:0];
        if (addr == 7'h17) pin2[g] <= wdata[4:0];
        if (addr == 7'h27) psel[g] <= wdata[4:0];
        if (addr == 7'h18) width[g] <= wdata[4:0];
        if (addr == 7'h19) poly[g][7:0] <= wdata;
        if (addr == 7'h1A) poly[g][15:8] <= wdata;
        if (addr == 7'h1B) init[g][7:0] <= wdata;
        if (addr == 7'h1C) init[g][15:8] <= wdata;
        if (addr == 7'h1D) resid[g][7:0] <= wdata;
        if (addr == 7'h1E) resid[g][15:8] <= wdata;
        if (addr == 7'h1F) inv[g] <= wdata[0];
        if (addr == 7'h20) stf[g] <= wdata[4:0];
        if (addr == 7'h21) irq[g] <= wdata[3:0];
        if (addr == 7'h22) plong[g] <= wdata;
        if (addr == 7'h23) ptime[g] <= wdata;
        if (addr == 7'h24) pmode[g] <= wdata[1:0];
        if (addr == 7'h25) mval[g] <= wdata;
        if (addr == 7'h26) mmask[g] <= wdata;
      end
    end
  end

  wire [4:0] flags = ok ? (g ? fifo_flags[9:5] : fifo_flags[4:0]) : 5'b00101;
  reg [7:0] want;                                       // what a read of `raddr` must give
  always @* begin
    want = 8'd0;
    if (raddr == 7'h00) want = 8'h5E;
    if (raddr == 7'h01) want = {6'd0, busy};
    if (raddr == 7'h02) want = sel;
    if (raddr == 7'h06) want = {3'd0, tstate};
    for (b = 0; b < 6; b = b + 1) if (raddr == 7'h07 + b) want = stage[8*b +: 8];
    if (raddr == 7'h16) want = stage[55:48];
    if (raddr == 7'h14) want = {3'd0, flags};
    // detector results, read only and the same whichever engine is selected
    if (raddr == 7'h28) want = {1'b0, auto_report[50:49], auto_report[4:0]};
    if (raddr == 7'h29) want = {4'd0, auto_report[8:5]};
    for (b = 0; b < 4; b = b + 1) if (raddr == 7'h2A + b) want = auto_report[9 + 8*b +: 8];
    if (raddr == 7'h2E) want = {4'd0, auto_report[44:41]};
    if (raddr == 7'h2F) want = {4'd0, auto_report[48:45]};
    if (raddr == 7'h13) want = flags[2] ? 8'd0 : g ? rx_head[15:8] : rx_head[7:0];
    if (raddr >= 7'h0E && raddr <= 7'h11 || raddr == 7'h17 || raddr == 7'h27) want = 8'd31;            // no engine selected: no pin
    if (ok) begin
      if (raddr == 7'h03) want = ctrl[g];
      if (raddr == 7'h04) want = per[g][7:0];
      if (raddr == 7'h05) want = per[g][15:8];
      if (raddr == 7'h0E) want = pline[g];
      if (raddr == 7'h0F) want = psck[g];
      if (raddr == 7'h10) want = pcs[g];
      if (raddr == 7'h11) want = pin1[g];
      if (raddr == 7'h17) want = pin2[g];
      if (raddr == 7'h27) want = psel[g];
      if (raddr == 7'h18) want = width[g];
      if (raddr == 7'h19) want = poly[g][7:0];
      if (raddr == 7'h1A) want = poly[g][15:8];
      if (raddr == 7'h1B) want = init[g][7:0];
      if (raddr == 7'h1C) want = init[g][15:8];
      if (raddr == 7'h1D) want = resid[g][7:0];
      if (raddr == 7'h1E) want = resid[g][15:8];
      if (raddr == 7'h1F) want = inv[g];
      if (raddr == 7'h20) want = stf[g];
      if (raddr == 7'h21) want = irq[g];
      if (raddr == 7'h22) want = plong[g];
      if (raddr == 7'h23) want = ptime[g];
      if (raddr == 7'h24) want = {6'd0, pmode[g]};
      if (raddr == 7'h25) want = mval[g];
      if (raddr == 7'h26) want = mmask[g];
    end
  end

  reg first = 1'b1;
  always @(posedge clk) first <= 1'b0;
  always @* if (first) assume (!rst_n);

  always @* if (!first) begin
    assert (p_sel == sel && p_staging == stage);
    assert (rdata == want);
    assert (tbl_waddr == tstate && tbl_wdata == stage[50:0] && tx_byte == wdata);
    for (e = 0; e < 2; e = e + 1) begin
      assert ({resync_en[e], open_drain[e], nrzi_en[e], stuff_en[e], enable[e]} == ctrl[e]);
      assert (period[16*e +: 16] == per[e] && irq_level[4*e +: 4] == irq[e] && stuff_cfg[5*e +: 5] == stf[e]);
      assert (crc_cfg[54*e +: 54] == {inv[e], resid[e], init[e], poly[e], width[e]});
      assert (out_pin[15*e +: 15] == {pcs[e], psck[e], pline[e]});
      assert (in_pin[10*e +: 10] == {pin2[e], pin1[e]} && select_pin[5*e +: 5] == psel[e]);
      assert (pulse_long[8*e +: 8] == plong[e] && pulse_timeout[8*e +: 8] == ptime[e] && {half[e], pulse_rx[e]} == pmode[e]);
      assert (match_cfg[16*e +: 16] == {mmask[e], mval[e]});
      // pulses go to the selected engine only
      assert (tbl_we[e]     == (wr_pulse && sel == e && addr == 7'h0D && !enable[e]));
      assert (tx_push[e]    == (wr_pulse && sel == e && addr == 7'h12));
      assert (rx_pop[e]     == (rd_pulse && sel == e && raddr == 7'h13));
      assert (fifo_clear[e] == (wr_pulse && sel == e && addr == 7'h15));
      if (tbl_we[e]) assert (!enable[e]);              // a running engine's table never changes
    end
  end
endmodule
