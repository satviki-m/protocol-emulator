/*
 * Copyright (c) 2026 Protocol Emulator contributors
 * SPDX-License-Identifier: Apache-2.0
 *
 * Protocol emulator: a few programmable engines, each running a state-table program (UART, SPI, I2C, CAN, USB-LS, ...),
 * configured by a host over SPI. See README.md.
 *
 *   host SPI --> host_spi_slave --> host_regs --> engine_block (x N) --> pin_matrix --> chip pins
 */
`default_nettype none

module tt_um_protocol_emulator (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);
  localparam N  = 2;            // engines
  localparam AB = 5;            // 32 states per engine
  localparam W  = 3 * (4 + AB) + 24;

  // ---- reset: the board's rst_n is not in step with clk. Two flip-flops make the whole chip leave reset on the same
  // clock edge (docs/review.md, item 4). Everything below uses rst_n_sync, except the pad enables (uio_oe), which
  // still follow rst_n directly so that the pads are released while the button is held, even before any clock edge.
  reg  [1:0] rst_sync;
  always @(posedge clk) rst_sync <= {rst_sync[0], rst_n};
  wire       rst_n_sync = rst_sync[1];           // press and release both take effect two clock edges later

  // ---- host link: ui_in[0] = SCK, ui_in[1] = CS_N, ui_in[2] = MOSI, uo_out[0] = MISO, uo_out[1] = IRQ ----
  wire [6:0] bus_addr, spi_addr;
  wire [7:0] bus_wdata, spi_wdata, bus_rdata;
  wire       bus_wr, bus_rd, spi_wr, spi_rd, spi_load;
  host_spi_slave host (
      .clk(clk), .rst_n(rst_n_sync), .sck_i(ui_in[0]), .csn_i(ui_in[1]), .mosi_i(ui_in[2]), .miso_o(uo_out[0]),
      .addr(spi_addr), .wdata(spi_wdata), .wr_pulse(spi_wr), .rd_pulse(spi_rd), .load(spi_load), .rdata(bus_rdata));

  // ---- protocol detector (docs/autodetect.md): works with no host. While it loads an engine it has the register bus ----
  wire        auto_busy, auto_wr, auto_move, auto_take, auto_on, auto_loaded, auto_known, auto_matched, auto_odd, auto_lost, auto_allowed, auto_break;
  wire        auto_confirmed, auto_ready;
  wire [6:0]  auto_addr;
  wire [7:0]  auto_wdata, auto_byte;
  wire [3:0]  auto_entry, auto_frame;
  wire [15:0] auto_features;
  wire [19:0] auto_unit;
  wire [1:0]  tx_pads, tx_request;
  wire [7:0]  matrix_uio_out, matrix_uio_oe;
  wire        auto_write = spi_wr && spi_addr == 7'h28;      // taken from SPI directly, so that a host can always stop it
  assign bus_addr  = auto_busy ? auto_addr  : spi_addr;
  assign bus_wdata = auto_busy ? auto_wdata : spi_wdata;
  assign bus_wr    = auto_busy ? auto_wr    : spi_wr;
  assign bus_rd    = spi_rd && !auto_busy;

  // ---- registers ----
  wire [N-1:0]      enable, stuff_en, nrzi_en, open_drain, resync_en, tbl_we, tx_push, rx_pop, fifo_clear, busy;
  wire [N*16-1:0]   period;
  wire [N*54-1:0]   crc_cfg;
  wire [N*5-1:0]    stuff_cfg;
  wire [N*4-1:0]    irq_level;
  wire [N*8-1:0]    pulse_long, pulse_timeout;
  wire [N-1:0]      pulse_rx, half;
  wire [N*16-1:0]   match_cfg;
  wire [N-1:0]      rx_irq;
  wire [N*3*5-1:0]  out_pin;
  wire [N*10-1:0]   in_pin;
  wire [N*5-1:0]    select_pin;
  wire [AB-1:0]     tbl_waddr;
  wire [W-1:0]      tbl_wdata;
  wire [7:0]        tx_byte;
  wire [N*8-1:0]    rx_head;
  wire [N*5-1:0]    fifo_flags;
  wire [N-1:0]      rx_push, rx_status;           // the bytes the engines receive, as they come
  wire [N*8-1:0]    rx_data;
  host_regs #(.N(N), .AB(AB), .W(W)) regs (
      .clk(clk), .rst_n(rst_n_sync), .addr(bus_addr), .raddr(spi_addr), .wdata(bus_wdata), .wr_pulse(bus_wr), .rd_pulse(bus_rd), .rdata(bus_rdata),
      .enable(enable), .stuff_en(stuff_en), .nrzi_en(nrzi_en), .open_drain(open_drain), .resync_en(resync_en), .period(period), .crc_cfg(crc_cfg), .stuff_cfg(stuff_cfg), .irq_level(irq_level),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(pulse_rx), .half(half), .match_cfg(match_cfg),
      .out_pin(out_pin), .in_pin(in_pin), .select_pin(select_pin), .tbl_we(tbl_we), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata),
      .tx_push(tx_push), .rx_pop(rx_pop), .fifo_clear(fifo_clear), .tx_byte(tx_byte),
      .busy(busy), .rx_head(rx_head), .fifo_flags(fifo_flags),
      .auto_report({auto_break, auto_odd, auto_matched, auto_frame, auto_unit, auto_features, auto_entry,
                    auto_allowed, auto_lost, auto_known, auto_loaded, auto_on}));

  autodetect detector (
      .clk(clk), .rst_n(rst_n_sync), .pin_a(uio_in[0]), .pin_b(uio_in[1]), .pin_start(ui_in[7]), .pin_calibrate(ui_in[6]),
      .host_start(auto_write && spi_wdata[0]), .host_stop(auto_write && !spi_wdata[0]),
      .bus_busy(auto_busy), .bus_addr(auto_addr), .bus_wdata(auto_wdata), .bus_wr(auto_wr),
      .host_takes_over(spi_wr && (spi_addr == 7'h03 || spi_addr == 7'h0D)),
      .tx_pads(tx_pads), .confirmed(auto_confirmed), .ready(auto_ready),
      .tx_request(tx_request), .tx_driving(auto_on ? uio_oe[1:0] : 2'b00),
      .rx_empty(fifo_flags[2]), .rx_overflow(fifo_flags[4]), .rx_head(rx_head[7:0]), .tx_full(fifo_flags[5+1]),
      .rx_push(rx_push[0]), .rx_status(rx_status[0]), .rx_data(rx_data[7:0]),
      .move(auto_move), .move_byte(auto_byte), .take(auto_take), .active(auto_on), .loaded(auto_loaded),
      .matched(auto_matched), .known(auto_known), .odd(auto_odd), .break_seen(auto_break), .lost(auto_lost), .entry(auto_entry), .features(auto_features), .unit(auto_unit),
      .frame_length(auto_frame));

  // the only way out for the two observed pins while the detector is on
  wire [1:0] gate_oe;
  tx_gate gate (
      .clk(clk), .rst_n(rst_n_sync), .enable_pin(ui_in[5]), .auto_on(auto_on), .tx_pads(tx_pads),
      .confirmed(auto_confirmed), .ready(auto_ready), .eng_oe(matrix_uio_oe[1:0]), .eng_out(matrix_uio_out[1:0]),
      .pad_oe(gate_oe), .pad_out(uio_out[1:0]), .request(tx_request), .allowed(auto_allowed));
  // No pad is driven while reset is held, also before the first clock edge, when the registers hold anything.
  assign uio_oe       = {8{rst_n}} & {matrix_uio_oe[7:2], gate_oe};
  assign uio_out[7:2] = matrix_uio_out[7:2];

  // A read of RX_DATA pops when the host has clocked the whole value out, and only if the value was a byte of the FIFO:
  // there was one when it was taken, the detector was not using the register bus, and it has not taken that byte since.
  reg [N-1:0] rx_had;
  integer     k;
  always @(posedge clk) begin
    if (spi_load)
      for (k = 0; k < N; k = k + 1) rx_had[k] <= !fifo_flags[k*5+2] && !auto_busy;
    if (auto_move || auto_take) rx_had[0] <= 1'b0;
  end

  // ---- engines ----
  wire [N*2-1:0] eng_in;                          // two input values per engine
  wire [N-1:0] deselect, active;
  wire [N-1:0] eng_line, eng_sck, eng_cs_n;
  // Engine 0 has a long transmit queue, whose bytes are in an SRAM block. The memory signals of the others are 0.
  wire [N-1:0]    mem_write, mem_read;
  wire [N*11-1:0] mem_addr;
  wire [N*8-1:0]  mem_wdata;
  wire [7:0]      mem_rdata;
  queue_sram queue_memory (.clk(clk), .write(mem_write[0]), .read(mem_read[0]), .addr(mem_addr[10:0]), .wdata(mem_wdata[7:0]), .rdata(mem_rdata));
  genvar e;
  generate
    for (e = 0; e < N; e = e + 1) begin : engines
      // Every engine is the same; only the reset values of its CRC and stuffing registers differ:
      // even engines start as CAN (CRC-15, stuff after 5 equal bits), odd engines as USB (CRC-5, a zero after 6 ones).
      engine_block #(.AB(AB), .W(W), .LONG_TX(e == 0)) blk (
          .clk(clk), .rst_n(rst_n_sync), .enable(enable[e]), .stuff_en(stuff_en[e]), .nrzi_en(nrzi_en[e]), .resync_en(resync_en[e]),
          .stuff_cfg(stuff_cfg[e*5 +: 5]), .crc_cfg(crc_cfg[e*54 +: 54]),
          .period(period[e*16 +: 16]), .half(half[e]),
          .pulse_long(pulse_long[e*8 +: 8]), .pulse_timeout(pulse_timeout[e*8 +: 8]), .pulse_rx(pulse_rx[e]), .match_cfg(match_cfg[e*16 +: 16]),
          .tbl_we(tbl_we[e]), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata),
          .tx_push(tx_push[e] || (e == 1 && auto_move)), .tx_byte((e == 1 && auto_move) ? auto_byte : tx_byte),
          .rx_pop((rx_pop[e] && rx_had[e]) || (e == 0 && (auto_move || auto_take))), .fifo_clear(fifo_clear[e]), .irq_level(irq_level[e*4 +: 4]), .rx_irq(rx_irq[e]),
          .busy(busy[e]), .rx_head(rx_head[e*8 +: 8]), .fifo_flags(fifo_flags[e*5 +: 5]),
          .rx_push(rx_push[e]), .rx_status(rx_status[e]), .rx_data(rx_data[e*8 +: 8]),
          .pin_in(eng_in[e*2]), .pin_in2(eng_in[e*2+1]), .deselect(deselect[e]), .active(active[e]), .line(eng_line[e]), .sck(eng_sck[e]), .cs_n(eng_cs_n[e]),
          .mem_write(mem_write[e]), .mem_read(mem_read[e]), .mem_addr(mem_addr[e*11 +: 11]), .mem_wdata(mem_wdata[e*8 +: 8]), .mem_rdata(mem_rdata));
    end
  endgenerate

  // ---- pins ----
  wire [N*3-1:0] out_val;
  generate
    for (e = 0; e < N; e = e + 1) begin : pack
      assign out_val[e*3 +: 3] = {eng_cs_n[e], eng_sck[e], eng_line[e]};   // order: line, sck, cs_n from the low end
    end
  endgenerate
  wire [5:0] pins_p5_p10;
  pin_matrix #(.N(N)) pins (
      .out_pin(out_pin), .out_val(out_val), .out_en(active), .out_od(open_drain), .in_pin(in_pin), .in_val(eng_in), .select_pin(select_pin), .deselect(deselect),
      .pins_in_low(ui_in[7:3]), .uio_in(uio_in), .pins_out_mid(pins_p5_p10), .uio_out(matrix_uio_out), .uio_oe(matrix_uio_oe));

  // While the detector is on, P6..P8 report: loaded, protocol known, bytes lost. (P5 is its UART, via the matrix.)
  assign uo_out[2]   = pins_p5_p10[0];
  assign uo_out[5:3] = auto_on ? {auto_lost, auto_known, auto_loaded} : pins_p5_p10[3:1];
  assign uo_out[7:6] = pins_p5_p10[5:4];
  assign uo_out[1]   = |rx_irq;                   // IRQ: some engine has at least its IRQ_LEVEL bytes waiting

  wire _unused = &{ena, mem_write[N-1:1], mem_read[N-1:1], mem_addr[N*11-1:11], mem_wdata[N*8-1:8], rx_push[N-1:1], rx_status[N-1:1], rx_data[N*8-1:8], 1'b0};
endmodule
