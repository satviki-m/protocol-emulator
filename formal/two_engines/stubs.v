// Stand-ins for formal/two_engines: the parts of the chip that are not in the two-copy proof.
`default_nettype none

// The host link: the register operations it would produce are free, and the proof constrains them (see the proof).
module host_spi_slave (
    input  wire       clk, rst_n, sck_i, csn_i, mosi_i,
    output wire       miso_o,
    output wire [6:0] addr,
    output wire [7:0] wdata,
    output wire       wr_pulse, rd_pulse, load,
    input  wire [7:0] rdata
);
  (* anyseq *) wire [6:0] a;
  (* anyseq *) wire [7:0] d;
  (* anyseq *) wire       w, r, l;
  assign {addr, wdata, wr_pulse, rd_pulse, load} = {a, d, w, r, l};
  assign miso_o = 1'b0;
  wire _unused = &{clk, rst_n, sck_i, csn_i, mosi_i, rdata, 1'b0};
endmodule

// The protocol detector, off: it has never been started (P4 low, no host start). formal/autodetect proves that it is
// then never active, and while it is not active it does not use the register bus, moves no bytes, and the pads are
// the engines' (formal/tx_gate).
module autodetect (
    input  wire        clk, rst_n, pin_a, pin_b, pin_start, pin_calibrate, host_start, host_stop,
    output wire        bus_busy,
    output reg  [6:0]  bus_addr,
    output reg  [7:0]  bus_wdata,
    output reg         bus_wr,
    input  wire        host_takes_over,
    output wire [1:0]  tx_pads,
    output wire        confirmed, ready,
    input  wire [1:0]  tx_request, tx_driving,
    input  wire        rx_empty, rx_overflow,
    input  wire [7:0]  rx_head,
    input  wire        tx_full, rx_push, rx_status,
    input  wire [7:0]  rx_data,
    output wire        move,
    output wire [7:0]  move_byte,
    output wire        take, active, loaded,
    output reg         matched,
    output wire        known,
    output reg         lost,
    output reg  [3:0]  entry,
    output reg  [15:0] features,
    output wire [19:0] unit,
    output reg  [3:0]  frame_length,
    output reg         odd
);
  assign {bus_busy, tx_pads, confirmed, ready, move, move_byte, take, active, loaded, known, unit} = 0;
  always @* begin
    {bus_addr, bus_wdata, bus_wr, matched, lost, entry, features, frame_length, odd} = 0;
  end
  wire _unused = &{clk, rst_n, pin_a, pin_b, pin_start, pin_calibrate, host_start, host_stop, host_takes_over,
                   tx_request, tx_driving, rx_empty, rx_overflow, rx_head, tx_full, rx_push, rx_status, rx_data, 1'b0};
endmodule

// Engine 0's SRAM: what it reads back is free (with WHO=0 the proof makes it the same in both copies).
module queue_sram (
    input  wire        clk, write, read,
    input  wire [10:0] addr,
    input  wire [7:0]  wdata,
    output wire [7:0]  rdata
);
  (* anyseq *) wire [7:0] r;
  assign rdata = r;
  wire _unused = &{clk, write, read, addr, wdata, 1'b0};
endmodule
