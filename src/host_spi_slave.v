// host_spi_slave: the host link. SPI mode 0, MSB first, one register access per chip-select.
//
//   write:  byte 1 = 1AAAAAAA (address), byte 2 = data      -> `wr_pulse` for one clock with addr/wdata
//   read :  byte 1 = 0AAAAAAA (address), byte 2 = (dummy)   -> the register's value is shifted out on MISO during byte 2
//
// The host's SCK, CS_N and MOSI are asynchronous to the chip clock: they are synchronized with two flip-flops and
// treated as data, never as a clock. Each SCK level must last at least 3 chip clocks (SCK at most a sixth of the chip
// clock). SCK has no glitch filter: a ringing edge shifts the access until CS_N rises.
`default_nettype none
module host_spi_slave (
    input  wire       clk,
    input  wire       rst_n,
    // pins
    input  wire       sck_i,
    input  wire       csn_i,
    input  wire       mosi_i,
    output wire       miso_o,
    // register bus
    output reg  [6:0] addr,
    output reg  [7:0] wdata,
    output reg        wr_pulse,      // write `wdata` to `addr` (one clock)
    output reg        rd_pulse,      // the host has clocked out the whole value of `addr` (one clock; use for pop-on-read)
    output wire       load,          // `rdata` is being taken in this clock
    input  wire [7:0] rdata          // value of the register at `addr` (combinational)
);
  // ---- synchronize the pins ----
  reg [2:0] sck_s;                   // [1] = synchronized SCK, [2] = its previous value
  reg [1:0] csn_s, mosi_s;
  always @(posedge clk) begin
    sck_s  <= {sck_s[1:0], sck_i};
    csn_s  <= {csn_s[0], csn_i};
    mosi_s <= {mosi_s[0], mosi_i};
  end
  wire active   = !csn_s[1];
  wire sck_rise = sck_s[1] && !sck_s[2];
  wire sck_fall = !sck_s[1] && sck_s[2];
  wire mosi     = mosi_s[1];

  // ---- one transaction ----
  reg [3:0] bit_count;               // rising SCK edges seen in this transaction
  /* verilator lint_off UNUSEDSIGNAL */
  reg [7:0] in_shift;                // bits received so far
  /* verilator lint_on UNUSEDSIGNAL */
  reg [7:0] out_shift;               // bits still to send
  reg       is_write;
  reg       load_pending;            // a read address just arrived: load the register value next clock
  reg       miso_r;
  wire [7:0] byte_in = {in_shift[6:0], mosi};   // the byte being completed on this rising edge

  assign miso_o = miso_r;
  assign load   = load_pending;

  always @(posedge clk) begin
    wr_pulse <= 1'b0;
    rd_pulse <= 1'b0;
    if (!rst_n || !active) begin
      bit_count    <= 4'd0;
      load_pending <= 1'b0;
      miso_r       <= 1'b0;
      out_shift    <= 8'd0;                       // MISO sends 0 in a write (without this, unknown after power-up)
      is_write     <= 1'b0;
    end else begin
      if (sck_rise) begin
        in_shift  <= byte_in;
        bit_count <= bit_count + 4'd1;
        if (bit_count == 4'd7) begin              // address byte complete
          is_write     <= byte_in[7];
          addr         <= byte_in[6:0];
          load_pending <= !byte_in[7];
        end
        if (bit_count == 4'd15 && is_write) begin // data byte complete
          wdata    <= byte_in;
          wr_pulse <= 1'b1;
        end
        if (bit_count == 4'd15 && !is_write) rd_pulse <= 1'b1;   // an aborted read pops nothing
      end
      if (load_pending) begin                     // one clock after the address: the register map has settled
        out_shift    <= rdata;
        load_pending <= 1'b0;
      end
      if (sck_fall && bit_count >= 4'd8) begin    // slave changes MISO on the falling edge
        miso_r    <= out_shift[7];
        out_shift <= {out_shift[6:0], 1'b0};
      end
    end
  end
endmodule
