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

  // ---- host link: ui_in[0] = SCK, ui_in[1] = CS_N, ui_in[2] = MOSI, uo_out[0] = MISO, uo_out[1] = IRQ ----
  wire [6:0] bus_addr;
  wire [7:0] bus_wdata, bus_rdata;
  wire       bus_wr, bus_rd;
  host_spi_slave host (
      .clk(clk), .rst_n(rst_n), .sck_i(ui_in[0]), .csn_i(ui_in[1]), .mosi_i(ui_in[2]), .miso_o(uo_out[0]),
      .addr(bus_addr), .wdata(bus_wdata), .wr_pulse(bus_wr), .rd_pulse(bus_rd), .rdata(bus_rdata));

  // ---- registers ----
  wire [N-1:0]      enable, stuff_en, nrzi_en, open_drain, resync_en, tbl_we, tx_push, rx_pop, fifo_clear, busy;
  wire [N*16-1:0]   period;
  wire [N*3*5-1:0]  out_pin;
  wire [N*10-1:0]   in_pin;
  wire [AB-1:0]     tbl_waddr;
  wire [W-1:0]      tbl_wdata;
  wire [7:0]        tx_byte;
  wire [N*8-1:0]    rx_head;
  wire [N*4-1:0]    fifo_flags;
  host_regs #(.N(N), .AB(AB), .W(W)) regs (
      .clk(clk), .rst_n(rst_n), .addr(bus_addr), .wdata(bus_wdata), .wr_pulse(bus_wr), .rd_pulse(bus_rd), .rdata(bus_rdata),
      .enable(enable), .stuff_en(stuff_en), .nrzi_en(nrzi_en), .open_drain(open_drain), .resync_en(resync_en), .period(period),
      .out_pin(out_pin), .in_pin(in_pin), .tbl_we(tbl_we), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata),
      .tx_push(tx_push), .rx_pop(rx_pop), .fifo_clear(fifo_clear), .tx_byte(tx_byte),
      .busy(busy), .rx_head(rx_head), .fifo_flags(fifo_flags));

  // ---- engines ----
  wire [N*2-1:0] eng_in;                          // two input values per engine
  wire [N-1:0] eng_line, eng_sck, eng_cs_n;
  genvar e;
  generate
    for (e = 0; e < N; e = e + 1) begin : engines
      // Even engines have a CAN-style pipeline (CRC-15, stuff after 5 equal bits);
      // odd engines have a USB-style one (CRC-5, stuff a zero after 6 ones). UART/SPI/I2C run on either.
      if (e % 2 == 0) begin : can_style
        engine_block #(.AB(AB), .W(W), .CRC_WIDTH(15), .CRC_POLY(15'h4599), .CRC_INIT(15'h0000), .CRC_INVERT(0), .CRC_RESIDUE(15'h0000),
                       .STUFF_LIMIT(5), .STUFF_ONLY_ONES(0)) blk (
            .clk(clk), .rst_n(rst_n), .enable(enable[e]), .stuff_en(stuff_en[e]), .nrzi_en(nrzi_en[e]), .resync_en(resync_en[e]),
            .period(period[e*16 +: 16]), .tbl_we(tbl_we[e]), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata),
            .tx_push(tx_push[e]), .tx_byte(tx_byte), .rx_pop(rx_pop[e]), .fifo_clear(fifo_clear[e]),
            .busy(busy[e]), .rx_head(rx_head[e*8 +: 8]), .fifo_flags(fifo_flags[e*4 +: 4]),
            .pin_in(eng_in[e*2]), .pin_in2(eng_in[e*2+1]), .line(eng_line[e]), .sck(eng_sck[e]), .cs_n(eng_cs_n[e]));
      end else begin : usb_style
        engine_block #(.AB(AB), .W(W), .CRC_WIDTH(5), .CRC_POLY(5'h05), .CRC_INIT(5'h1F), .CRC_INVERT(1), .CRC_RESIDUE(5'b01100),
                       .STUFF_LIMIT(6), .STUFF_ONLY_ONES(1)) blk (
            .clk(clk), .rst_n(rst_n), .enable(enable[e]), .stuff_en(stuff_en[e]), .nrzi_en(nrzi_en[e]), .resync_en(resync_en[e]),
            .period(period[e*16 +: 16]), .tbl_we(tbl_we[e]), .tbl_waddr(tbl_waddr), .tbl_wdata(tbl_wdata),
            .tx_push(tx_push[e]), .tx_byte(tx_byte), .rx_pop(rx_pop[e]), .fifo_clear(fifo_clear[e]),
            .busy(busy[e]), .rx_head(rx_head[e*8 +: 8]), .fifo_flags(fifo_flags[e*4 +: 4]),
            .pin_in(eng_in[e*2]), .pin_in2(eng_in[e*2+1]), .line(eng_line[e]), .sck(eng_sck[e]), .cs_n(eng_cs_n[e]));
      end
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
      .out_pin(out_pin), .out_val(out_val), .out_en(enable), .out_od(open_drain), .in_pin(in_pin), .in_val(eng_in),
      .pins_in_low(ui_in[7:3]), .uio_in(uio_in), .pins_out_mid(pins_p5_p10), .uio_out(uio_out), .uio_oe(uio_oe));

  assign uo_out[7:2] = pins_p5_p10;
  wire [N-1:0] fifo_rx_empty;
  assign uo_out[1]   = |(~fifo_rx_empty);         // IRQ: some engine has received data waiting
  generate
    for (e = 0; e < N; e = e + 1) begin : irq
      assign fifo_rx_empty[e] = fifo_flags[e*4 + 2];
    end
  endgenerate

  wire _unused = &{ena, 1'b0};
endmodule
