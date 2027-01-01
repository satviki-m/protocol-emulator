// host_regs: the register map the host sees over SPI. Every per-engine register belongs to the engine chosen in SEL.
//
//  addr  name        access  meaning
//  0x00  ID          R       0x5E
//  0x01  STATUS      R       bit e = engine e is mid-frame (its state is not state 0)
//  0x02  SEL         RW      selected engine
//  0x03  CTRL        RW      bit0 enable (also releases reset), bit1 stuffing, bit2 NRZI, bit3 open drain, bit4 receive resync
//  0x04  PERIOD_LO   RW      tick period in clocks, low byte   (0 or 1 = a tick every clock)
//  0x05  PERIOD_HI   RW      ... high byte
//  0x06  TBL_STATE   RW      state number to write
//  0x07..0x0C TBL_B0..TBL_B5 RW  staging bytes of the table word (B0 = bits 7:0, ...); 0x16 TBL_B6 is the 7th (bits 55:48)
//  0x0D  TBL_COMMIT  W       copy the staging bytes into table[SEL][TBL_STATE]; ignored while the engine is enabled
//  0x0E  PIN_LINE    RW      pin number driven by the `line` signal (31 = none)
//  0x0F  PIN_SCK     RW      ... `sck`
//  0x10  PIN_CS      RW      ... `cs_n`
//  0x11  PIN_IN      RW      pin number the engine's input reads
//  0x21 IRQ_LEVEL   RW      IRQ is raised while this many received bytes wait (1..8; 0: never; reset 1)
//  0x20 STUFF       RW      bit stuffing rule {only_ones[4], limit[3:0]} (reset: even engines 5 / either value, odd engines 6 / ones only)
//  0x18 CRC_WIDTH (1..16), 0x19/0x1A CRC_POLY lo/hi, 0x1B/0x1C CRC_INIT lo/hi, 0x1D/0x1E CRC_RESIDUE lo/hi, 0x1F CRC_INVERT (bit 0):
//       the CRC of the selected engine (reset: even engines CAN-15, odd engines USB-5, inverted); see crc_serial.v
//  0x22 PULSE_LONG  RW      input pulses of at least this many ticks count as long (reset 255)
//  0x23 PULSE_TIMEOUT RW    `timeout` holds after this many ticks without an input edge (reset 255)
//  0x24 MODE        RW      bit0 receive pulse widths: recv_* and `sample` take "was the last pulse long?"
//  0x25 MATCH       RW      condition `rx_match` holds when the received byte equals MATCH in the bits set in MASK (reset 0x00)
//  0x26 MASK        RW      ... (reset 0xFF: all 8 bits compared)
//  0x27 PIN_SELECT  RW      select pin: while this pin is high the engine is held in reset and drives nothing (chip select of an
//                           SPI peripheral); 31 = none, always selected (reset)
//  0x28 AUTO        RW      protocol detector. Write bit0: 1 start, 0 stop. Read: bit0 on, 1 loaded, 2 known,
//                           3 bytes lost, 4 transmit gate open, 5 a signature matched, 6 the parity is odd,
//                           7 a break was seen on the UART (held low for longer than a frame, as LIN and DMX512 do)
//  0x29 AUTO_ENTRY  R       signature that matched; 0x2A/0x2B features, 0x2C..0x2E bit time in clocks, 0x2F frame length
//  0x16  TBL_B6, 0x17  PIN_IN2  second input pin of the engine (condition `se0` = both inputs low; USB end of packet)
//  0x12  TX_DATA     W       push a byte into the engine's transmit FIFO
//  0x13  RX_DATA     R       pop a byte from the engine's receive FIFO (0 if empty)
//  0x14  FIFO_STATUS R       bit0 tx empty, bit1 tx full, bit2 rx empty, bit3 rx full, bit4 rx overflow (a received byte was lost because the FIFO was full; sticky until FIFO_CLEAR)
//  0x15  FIFO_CLEAR  W       empty both FIFOs of the selected engine
`default_nettype none
module host_regs #(
    parameter N  = 2,
    parameter AB = 4,                      // state address bits
    parameter W  = 51                      // table word width (must be <= 56)
) (
    input  wire         clk,
    input  wire         rst_n,
    // bus from the SPI slave
    input  wire [6:0]   addr,           // of a write
    input  wire [6:0]   raddr,          // of the host's read: the detector's writes do not disturb it
    input  wire [7:0]   wdata,
    input  wire         wr_pulse,
    input  wire         rd_pulse,
    output reg  [7:0]   rdata,
    // per-engine configuration (outputs, packed)
    output wire [N-1:0]     enable,
    output wire [N-1:0]     stuff_en,
    output wire [N-1:0]     nrzi_en,
    output wire [N-1:0]     open_drain,
    output wire [N-1:0]     resync_en,
    output wire [N*16-1:0]  period,
    output wire [N*4-1:0]   irq_level,      // per engine: received bytes that raise IRQ (0: never)
    output wire [N*5-1:0]   stuff_cfg,      // per engine: {only_ones, limit[3:0]}
    output wire [N*8-1:0]   pulse_long,
    output wire [N*8-1:0]   pulse_timeout,
    output wire [N-1:0]     pulse_rx,
    output wire [N-1:0]     half,                     // ticks of half a clock more
    output wire [N*16-1:0]  match_cfg,      // per engine: {mask[7:0], match[7:0]}
    output wire [N*54-1:0]  crc_cfg,        // per engine: {invert, residue[15:0], init[15:0], poly[15:0], width[4:0]}
    output wire [N*3*5-1:0] out_pin,
    output wire [N*10-1:0]  in_pin,         // per engine: input pin 1 (low 5 bits), input pin 2
    output wire [N*5-1:0]   select_pin,     // per engine: pin that must be low for the engine to run (31: none)
    // table writes
    output wire [N-1:0]     tbl_we,
    output wire [AB-1:0]    tbl_waddr,
    output wire [W-1:0]     tbl_wdata,
    // FIFO access to the selected engine
    output wire [N-1:0]     tx_push,
    output wire [N-1:0]     rx_pop,
    output wire [N-1:0]     fifo_clear,
    output wire [7:0]       tx_byte,
    // status from the engines
    input  wire [N-1:0]     busy,
    input  wire [N*8-1:0]   rx_head,       // each engine's oldest received byte
    input  wire [N*5-1:0]   fifo_flags,    // per engine: {rx_overflow, rx_full, rx_empty, tx_full, tx_empty}
    // protocol detector: {break seen[51], odd, matched, frame length[48:45], unit[44:25], features[24:9], entry[8:5], allowed, lost, known, loaded, on}
    input  wire [51:0]      auto_report
);
  localparam [6:0] A_ID = 7'h00, A_STATUS = 7'h01, A_SEL = 7'h02, A_CTRL = 7'h03, A_PER_LO = 7'h04, A_PER_HI = 7'h05,
                   A_TBL_STATE = 7'h06, A_TBL_B0 = 7'h07, A_TBL_COMMIT = 7'h0D,
                   A_PIN_LINE = 7'h0E, A_PIN_SCK = 7'h0F, A_PIN_CS = 7'h10, A_PIN_IN = 7'h11,
                   A_TX = 7'h12, A_RX = 7'h13, A_FIFO_STATUS = 7'h14, A_FIFO_CLEAR = 7'h15, A_TBL_B6 = 7'h16, A_PIN_IN2 = 7'h17,
                   A_CRC_WIDTH = 7'h18, A_CRC_POLY = 7'h19, A_CRC_INIT = 7'h1B, A_CRC_RESIDUE = 7'h1D, A_CRC_INVERT = 7'h1F, A_STUFF = 7'h20, A_IRQ_LEVEL = 7'h21,
                   A_PULSE_LONG = 7'h22, A_PULSE_TIMEOUT = 7'h23, A_MODE = 7'h24, A_MATCH = 7'h25, A_MASK = 7'h26, A_PIN_SELECT = 7'h27,
                   A_AUTO = 7'h28, A_AUTO_ENTRY = 7'h29, A_AUTO_FEAT = 7'h2A, A_AUTO_UNIT = 7'h2C, A_AUTO_FRAME = 7'h2F;

  reg [4:0]  ctrl      [0:N-1];
  reg [15:0] per       [0:N-1];
  reg [4:0]  pin_line  [0:N-1];
  reg [4:0]  pin_sck   [0:N-1];
  reg [4:0]  pin_cs    [0:N-1];
  reg [4:0]  pin_in    [0:N-1];
  reg [4:0]  pin_in2   [0:N-1];
  reg [4:0]  pin_sel   [0:N-1];
  reg [3:0]  irq_at    [0:N-1];
  reg [4:0]  stuff     [0:N-1];             // stuffing rule, see stuff_cfg
  reg [53:0] crc       [0:N-1];             // CRC settings, see crc_cfg
  reg [7:0]  long_at   [0:N-1];
  reg [7:0]  idle_at   [0:N-1];
  reg  [1:0]  mode      [0:N-1];                      // {half, pulse_rx}
  reg [7:0]  match_v   [0:N-1];
  reg [7:0]  mask_v    [0:N-1];
  reg [7:0]  sel;
  reg [AB-1:0] tbl_state;
  reg [55:0] staging;

  localparam SB = (N > 1) ? $clog2(N) : 1;
  wire sel_ok = (sel < N);                  // out of range: no engine
  wire [SB-1:0] s = sel[SB-1:0];            // index of the selected engine, meaningful only while sel_ok

  // ---- writes ----
  integer i;
  always @(posedge clk) begin
    if (!rst_n) begin
      sel <= 8'd0;
      tbl_state <= {AB{1'b0}};
      staging <= 56'd0;
      for (i = 0; i < N; i = i + 1) begin
        ctrl[i] <= 5'd0;  per[i] <= 16'd1;
        irq_at[i] <= 4'd1;                                // interrupt as soon as one byte waits
        long_at[i] <= 8'hFF;  idle_at[i] <= 8'hFF;  mode[i] <= 2'b00;
        match_v[i] <= 8'h00;  mask_v[i] <= 8'hFF;          // rx_match: rx == 0x00
        stuff[i] <= (i % 2 == 0) ? 5'h05 : 5'h16;     // CAN: limit 5, either value; USB: limit 6, ones only
        // CRC at reset: even engines CAN-15, odd engines USB-5 (so the shipped programs work without any setup)
        crc[i] <= (i % 2 == 0) ? {1'b0, 16'h0000, 16'h0000, 16'h4599, 5'd15}
                               : {1'b1, 16'h000C, 16'h001F, 16'h0005, 5'd5};
        pin_line[i] <= 5'd31;  pin_sck[i] <= 5'd31;  pin_cs[i] <= 5'd31;  pin_in[i] <= 5'd31;  pin_in2[i] <= 5'd31;  pin_sel[i] <= 5'd31;
      end
    end else if (wr_pulse) begin
      case (addr)
        A_SEL:       sel <= wdata;
        A_TBL_STATE: tbl_state <= wdata[AB-1:0];
        A_TBL_B0 + 7'd0: staging[7:0]   <= wdata;
        A_TBL_B0 + 7'd1: staging[15:8]  <= wdata;
        A_TBL_B0 + 7'd2: staging[23:16] <= wdata;
        A_TBL_B0 + 7'd3: staging[31:24] <= wdata;
        A_TBL_B0 + 7'd4: staging[39:32] <= wdata;
        A_TBL_B0 + 7'd5: staging[47:40] <= wdata;
        A_TBL_B6: staging[55:48] <= wdata;
        default: ;
      endcase
      if (sel_ok) case (addr)
        A_CTRL:     ctrl[s]     <= wdata[4:0];
        A_PER_LO:   per[s][7:0] <= wdata;
        A_PER_HI:   per[s][15:8] <= wdata;
        A_PIN_LINE: pin_line[s] <= wdata[4:0];
        A_PIN_SCK:  pin_sck[s]  <= wdata[4:0];
        A_PIN_CS:   pin_cs[s]   <= wdata[4:0];
        A_PIN_IN:   pin_in[s]   <= wdata[4:0];
        A_PIN_IN2:  pin_in2[s]  <= wdata[4:0];
        A_PIN_SELECT: pin_sel[s] <= wdata[4:0];
        A_IRQ_LEVEL:     irq_at[s]      <= wdata[3:0];
        A_STUFF:         stuff[s]       <= wdata[4:0];
        A_PULSE_LONG:    long_at[s]     <= wdata;
        A_PULSE_TIMEOUT: idle_at[s]     <= wdata;
        A_MODE:          mode[s]        <= wdata[1:0];
        A_MATCH:         match_v[s]     <= wdata;
        A_MASK:          mask_v[s]      <= wdata;
        A_CRC_WIDTH:     crc[s][4:0]    <= wdata[4:0];
        A_CRC_POLY:      crc[s][12:5]   <= wdata;
        A_CRC_POLY + 1:  crc[s][20:13]  <= wdata;
        A_CRC_INIT:      crc[s][28:21]  <= wdata;
        A_CRC_INIT + 1:  crc[s][36:29]  <= wdata;
        A_CRC_RESIDUE:   crc[s][44:37]  <= wdata;
        A_CRC_RESIDUE + 1: crc[s][52:45] <= wdata;
        A_CRC_INVERT:    crc[s][53]     <= wdata[0];
        default: ;
      endcase
    end
  end

  // ---- actions that are pulses to other modules ----
  genvar e;
  generate
    for (e = 0; e < N; e = e + 1) begin : per_engine
      wire mine = sel_ok && (sel == e);
      assign enable[e]     = ctrl[e][0];
      assign stuff_en[e]   = ctrl[e][1];
      assign nrzi_en[e]    = ctrl[e][2];
      assign open_drain[e] = ctrl[e][3];
      assign resync_en[e]  = ctrl[e][4];
      assign period[e*16 +: 16] = per[e];
      assign crc_cfg[e*54 +: 54] = crc[e];
      assign stuff_cfg[e*5 +: 5] = stuff[e];
      assign pulse_long[e*8 +: 8] = long_at[e];
      assign pulse_timeout[e*8 +: 8] = idle_at[e];
      assign {half[e], pulse_rx[e]} = mode[e];
      assign match_cfg[e*16 +: 16] = {mask_v[e], match_v[e]};
      assign irq_level[e*4 +: 4] = irq_at[e];
      assign out_pin[(e*3+0)*5 +: 5] = pin_line[e];
      assign out_pin[(e*3+1)*5 +: 5] = pin_sck[e];
      assign out_pin[(e*3+2)*5 +: 5] = pin_cs[e];
      assign in_pin[e*10 +: 5]       = pin_in[e];
      assign in_pin[e*10+5 +: 5]     = pin_in2[e];
      assign select_pin[e*5 +: 5]    = pin_sel[e];
      assign tbl_we[e]     = wr_pulse && mine && (addr == A_TBL_COMMIT) && !ctrl[e][0];   // only while disabled
      assign tx_push[e]    = wr_pulse && mine && (addr == A_TX);
      assign rx_pop[e]     = rd_pulse && mine && (raddr == A_RX);
      assign fifo_clear[e] = wr_pulse && mine && (addr == A_FIFO_CLEAR);
    end
  endgenerate
  assign tbl_waddr = tbl_state;
  assign tbl_wdata = staging[W-1:0];
  assign tx_byte   = wdata;

  // ---- reads ----
  wire [4:0] sel_ctrl  = sel_ok ? ctrl[s] : 5'd0;
  wire [15:0] sel_per  = sel_ok ? per[s]  : 16'd0;
  wire [7:0] sel_rx    = sel_ok ? rx_head[s*8 +: 8] : 8'd0;
  wire [53:0] sel_crc = sel_ok ? crc[s] : 54'd0;
  wire [4:0] sel_flags = sel_ok ? fifo_flags[s*5 +: 5] : 5'b00101;
  always @* begin
    case (raddr)
      A_ID:         rdata = 8'h5E;
      A_STATUS:     rdata = {{(8-N){1'b0}}, busy};
      A_SEL:        rdata = sel;
      A_CTRL:       rdata = {3'd0, sel_ctrl};
      A_PER_LO:     rdata = sel_per[7:0];
      A_PER_HI:     rdata = sel_per[15:8];
      A_TBL_STATE:  rdata = {{(8-AB){1'b0}}, tbl_state};
      A_TBL_B0 + 7'd0: rdata = staging[7:0];
      A_TBL_B0 + 7'd1: rdata = staging[15:8];
      A_TBL_B0 + 7'd2: rdata = staging[23:16];
      A_TBL_B0 + 7'd3: rdata = staging[31:24];
      A_TBL_B0 + 7'd4: rdata = staging[39:32];
      A_TBL_B0 + 7'd5: rdata = staging[47:40];
      A_TBL_B6: rdata = staging[55:48];
      A_PIN_LINE:   rdata = {3'd0, sel_ok ? pin_line[s] : 5'd31};
      A_PIN_SCK:    rdata = {3'd0, sel_ok ? pin_sck[s]  : 5'd31};
      A_PIN_CS:     rdata = {3'd0, sel_ok ? pin_cs[s]   : 5'd31};
      A_PIN_IN:     rdata = {3'd0, sel_ok ? pin_in[s]   : 5'd31};
      A_PIN_IN2:    rdata = {3'd0, sel_ok ? pin_in2[s]  : 5'd31};
      A_PIN_SELECT: rdata = {3'd0, sel_ok ? pin_sel[s]  : 5'd31};
      A_IRQ_LEVEL:     rdata = {4'd0, sel_ok ? irq_at[s] : 4'd0};
      A_STUFF:         rdata = {3'd0, sel_ok ? stuff[s] : 5'd0};
      A_PULSE_LONG:    rdata = sel_ok ? long_at[s] : 8'd0;
      A_PULSE_TIMEOUT: rdata = sel_ok ? idle_at[s] : 8'd0;
      A_MODE:          rdata = {6'd0, sel_ok ? mode[s] : 2'b00};
      A_MATCH:         rdata = sel_ok ? match_v[s] : 8'd0;
      A_MASK:          rdata = sel_ok ? mask_v[s] : 8'd0;
      A_CRC_WIDTH:     rdata = {3'd0, sel_crc[4:0]};
      A_CRC_POLY:      rdata = sel_crc[12:5];
      A_CRC_POLY + 1:  rdata = sel_crc[20:13];
      A_CRC_INIT:      rdata = sel_crc[28:21];
      A_CRC_INIT + 1:  rdata = sel_crc[36:29];
      A_CRC_RESIDUE:   rdata = sel_crc[44:37];
      A_CRC_RESIDUE + 1: rdata = sel_crc[52:45];
      A_CRC_INVERT:    rdata = {7'd0, sel_crc[53]};
      A_AUTO:             rdata = {auto_report[51:49], auto_report[4:0]};
      A_AUTO_ENTRY:       rdata = {4'd0, auto_report[8:5]};
      A_AUTO_FEAT:        rdata = auto_report[16:9];
      A_AUTO_FEAT + 7'd1: rdata = auto_report[24:17];
      A_AUTO_UNIT:        rdata = auto_report[32:25];
      A_AUTO_UNIT + 7'd1: rdata = auto_report[40:33];
      A_AUTO_UNIT + 7'd2: rdata = {4'd0, auto_report[44:41]};
      A_AUTO_FRAME:       rdata = {4'd0, auto_report[48:45]};
      A_RX:         rdata = sel_flags[2] ? 8'd0 : sel_rx;      // flags[2] = rx empty
      A_FIFO_STATUS: rdata = {3'd0, sel_flags};
      default:      rdata = 8'd0;
    endcase
  end
endmodule
