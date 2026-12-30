// engine_block: one complete engine = tick generator + state table + transmit/receive FIFOs + the engine itself.
// The host configures it through host_regs; the pin side is three output signals and one input.
// While `enable` is 0 the engine is held in reset (table writes are only accepted then). So it is while its select pin is
// high: an SPI peripheral then starts each message afresh, and lets go of MISO in between. The FIFOs keep their bytes.
`default_nettype none
module engine_block #(
    parameter AB = 4,                                  // state address bits: 2^AB states
    parameter W  = 3 * (4 + AB) + 24,                  // table word width, see sw/compiler/smc.py
    parameter LONG_TX = 0                              // 1: the transmit queue is 2048 bytes in the SRAM, 0: 8 bytes
) (
    input  wire          clk,
    input  wire          rst_n,
    // configuration from the host registers
    input  wire          enable,
    input  wire          stuff_en,
    input  wire          nrzi_en,
    input  wire          resync_en,
    input  wire [4:0]    stuff_cfg,                    // {only_ones, limit[3:0]}
    input  wire [53:0]   crc_cfg,                      // {invert, residue[15:0], init[15:0], poly[15:0], width[4:0]}
    input  wire [15:0]   period,
    input  wire          half,
    input  wire [7:0]    pulse_long,
    input  wire [7:0]    pulse_timeout,
    input  wire          pulse_rx,
    input  wire [15:0]   match_cfg,                    // {mask[7:0], match[7:0]} for `rx_match`
    input  wire          tbl_we,
    input  wire [AB-1:0] tbl_waddr,
    input  wire [W-1:0]  tbl_wdata,
    input  wire          tx_push,
    input  wire [7:0]    tx_byte,
    input  wire          rx_pop,
    input  wire          fifo_clear,
    input  wire [3:0]    irq_level,                    // received bytes waiting that raise the interrupt (0: never)
    output wire          rx_irq,
    // status to the host registers
    output wire          busy,
    output wire [7:0]    rx_head,
    output wire [4:0]    fifo_flags,                   // {rx_overflow, rx_full, rx_empty, tx_full, tx_empty}
    // what the engine receives, as it happens (the protocol detector checks it)
    output wire          rx_push,
    output wire          rx_status,
    output wire [7:0]    rx_data,
    // pins
    input  wire          pin_in,
    input  wire          pin_in2,                      // second input (USB: the other data line)
    input  wire          deselect,                     // the select pin is high (chip select of an SPI peripheral)
    output wire          active,                       // enabled and selected: the outputs may drive pins
    output wire          line,
    output wire          sck,
    output wire          cs_n,
    // the memory of a long transmit queue
    output wire          mem_write,
    output wire          mem_read,
    output wire [10:0]   mem_addr,
    output wire [7:0]    mem_wdata,
    input  wire [7:0]    mem_rdata
);
  // The input pin is asynchronous to the chip clock: two flip-flops before the engine sees it.
  reg [1:0] pin_sync_ff, pin2_sync_ff, deselect_ff;
  always @(posedge clk) begin
    pin_sync_ff  <= {pin_sync_ff[0],  pin_in};
    pin2_sync_ff <= {pin2_sync_ff[0], pin_in2};
    deselect_ff  <= {deselect_ff[0],  deselect};
  end
  wire pin_sync  = pin_sync_ff[1];
  wire pin2_sync = pin2_sync_ff[1];
  assign active  = enable && !deselect_ff[1];
  wire engine_rst_n = rst_n && active;

  wire tick;
  tick_gen ticker (.clk(clk), .rst_n(rst_n), .run(active), .period(period), .half(half), .tick(tick));

  wire [(1<<AB)*W-1:0] tbl;
  table_mem #(.NS(1 << AB), .W(W), .AB(AB)) table_store (
      .clk(clk), .we(tbl_we), .waddr(tbl_waddr), .wdata(tbl_wdata), .tbl(tbl));

  wire [AB-1:0] state;

  // transmit FIFO: host -> engine
  wire [7:0] tx_data;
  wire       tx_empty, tx_full, pop, keep, rewind;
  generate
    if (LONG_TX) begin : long_queue
      sram_fifo tx_fifo (.clk(clk), .rst_n(rst_n), .clear(fifo_clear), .push(tx_push), .din(tx_byte),
                         .pop(pop), .dout(tx_data), .empty(tx_empty), .full(tx_full),
                         .keep(keep), .rewind(rewind), .idle(state == 0),
                         .mem_write(mem_write), .mem_read(mem_read), .mem_addr(mem_addr), .mem_wdata(mem_wdata), .mem_rdata(mem_rdata));
    end else begin : short_queue
      /* verilator lint_off PINCONNECTEMPTY */   // outputs this block has no use for
      // too short to keep a message: `rewind` throws away what is left of it
      byte_fifo tx_fifo (.clk(clk), .rst_n(rst_n), .clear(fifo_clear || rewind), .push(tx_push), .din(tx_byte),
                         .pop(pop), .dout(tx_data), .empty(tx_empty), .full(tx_full), .level(), .overflow());
      /* verilator lint_on PINCONNECTEMPTY */
      assign {mem_write, mem_read, mem_addr, mem_wdata} = 21'd0;
      wire _unused = &{mem_rdata, keep, 1'b0};
    end
  endgenerate

  // receive FIFO: engine -> host, 16 bytes
  wire       rx_empty, rx_full, rx_overflow;
  wire [4:0] rx_level;
  byte_fifo #(.DEPTH_BITS(4)) rx_fifo (.clk(clk), .rst_n(rst_n), .clear(fifo_clear), .push(rx_push), .din(rx_data),
                     .pop(rx_pop), .dout(rx_head), .empty(rx_empty), .full(rx_full), .level(rx_level), .overflow(rx_overflow));
  assign rx_irq = (irq_level != 4'd0) && (rx_level >= {1'b0, irq_level});

  /* verilator lint_off PINCONNECTEMPTY */   // the unconnected outputs exist for the formal proofs
  engine_slice #(.ABITS(AB)) engine (
      .clk(clk), .rst_n(engine_rst_n), .tick(tick), .tbl(tbl),
      .tx_valid(!tx_empty), .tx_data(tx_data), .miso(pin_sync), .miso2(pin2_sync), .stuff_en(stuff_en), .nrzi_en(nrzi_en), .resync_en(resync_en), .stuff_limit(stuff_cfg[3:0]), .stuff_only_ones(stuff_cfg[4]),
      .crc_width(crc_cfg[4:0]), .crc_poly(crc_cfg[20:5]), .crc_init(crc_cfg[36:21]), .crc_residue(crc_cfg[52:37]), .crc_invert(crc_cfg[53]),
      .pulse_long(pulse_long), .pulse_timeout(pulse_timeout), .pulse_rx(pulse_rx),
      .match_byte(match_cfg[7:0]), .match_mask(match_cfg[15:8]),
      .pop(pop), .keep(keep), .rewind(rewind), .bit_sent(), .rx_push(rx_push), .rx_data(rx_data), .rx_status(rx_status),
      .line(line), .sck(sck), .cs_n(cs_n),
      .state(state), .c0(), .c1(), .dwell_o(), .sh_o(), .rx_o(), .rx_state_o(), .tx_state_o());
  /* verilator lint_on PINCONNECTEMPTY */

  assign busy       = active && (state != 0);
  assign fifo_flags = {rx_overflow, rx_full, rx_empty, tx_full, tx_empty};
endmodule
