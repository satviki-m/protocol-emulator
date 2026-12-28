// Program-level proof: the USB low-speed token receivers (programs/usb_ls_token_rx.sm and, with -DEOP,
// usb_ls_token_rx_eop.sm) on the real engine RTL, for ANY input waveform, any tick pattern, resync on or off.
//
// Spec, with the monitor below doing its own NRZI decode, stuff-bit removal (a bit after six ones) and CRC-5:
//   * after data bits 8, 16, 24 and 32 of a packet one byte is delivered, holding the last 8 data bits (first one on top)
//   * no data bit is skipped or counted twice, and a stuff bit is never counted
//   * then one status byte {stuff error, CRC ok} is delivered: CRC-5 over data bits 17..32 only, residue 01100
//   * a packet starts only on a K (D- low; with EOP: D+ high)
//   * with EOP: the status byte is delivered only after SE0 (both data lines low) was seen, and a packet that shows SE0
//     before its first field byte is complete (a handshake) ends there with the status byte
// It says where the program delivers what for whatever arrives; it does not say the sampling points are well placed
// inside a bit (that is checked by the test vector in usb_rx_cover.v and the cocotb tests).
`default_nettype none
`include "table.vh"
module usb_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso,          // D- (J = 1, K = 0)
    input wire miso2,         // D+ (used by the EOP program only)
    input wire resync_en,
    output wire       rx_push_o,     // for usb_rx_cover.v
    output wire [7:0] rx_data_o
);
  // state numbers, in the order the program lists them
  localparam IDLE = 0, HALF = 1, SYNC = 2, P1 = 3, PID = 4, P2 = 5, D1 = 6, P3 = 7, D2 = 8, P4 = 9;
`ifdef EOP
  localparam EOPW = 10, ST = 11;
`else
  localparam ST = 10;
`endif

  wire             rx_push;
  wire [7:0]       rx_data, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]       c0;
  wire [4:0]       dwell_o;
  wire [22:0]      rx_state_o;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0), .match_byte(8'h00), .match_mask(8'hFF),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(miso2),
      .stuff_en(1'b1), .nrzi_en(1'b1), .stuff_limit(4'd6), .stuff_only_ones(1'b1), .resync_en(resync_en),
      .crc_width(5'd5), .crc_poly(16'h0005), .crc_init(16'h001F), .crc_residue(16'h000C), .crc_invert(1'b1),
      .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .dwell_o(dwell_o), .rx_o(rx_o),
      .rx_state_o(rx_state_o));

  assign rx_push_o = rx_push;
  assign rx_data_o = rx_data;

  // ---- monitor ----
  reg f_past = 1'b0;
  reg f_executed = 1'b0;          // a state was entered at the previous clock edge (its block op ran)
  reg f_level, f_level2;          // the input levels at that edge
  always @(posedge clk) begin
    f_past     <= 1'b1;
    f_executed <= rst_n && tick && dwell_o == 0;
    f_level    <= miso;
    f_level2   <= miso2;
  end

  reg       r_prev, r_err;        // NRZI level of the last wire bit; a stuffing violation was seen
  reg [3:0] r_ones;               // ones in a row
  reg [5:0] r_n;                  // data bits so far in this packet
  reg [7:0] r_byte;               // the last 8 of them
  reg [4:0] r_crc;

  wire start = f_executed && state == IDLE;
  wire onwire = f_executed && (state == SYNC || state == PID || state == D1 || state == D2);
  wire stuffed = (r_ones >= 4'd6);
  wire value = (f_level == r_prev);                       // NRZI: no change is a 1
  wire data = onwire && !stuffed;

  wire       prev = start ? 1'b1 : onwire ? f_level : r_prev;
  wire [3:0] ones = start ? 4'd0 : !onwire ? r_ones : value ? r_ones + 4'd1 : 4'd0;
  wire       err  = start ? 1'b0 : r_err || (onwire && stuffed && value);
  wire [5:0] n    = start ? 6'd0 : r_n + {5'd0, data};
  wire [7:0] byt  = data ? {r_byte[6:0], value} : r_byte;
  wire [4:0] crc  = start ? 5'h1F : (data && r_n >= 6'd16) ? {r_crc[3:0], 1'b0} ^ ((r_crc[4] ^ value) ? 5'h05 : 5'h00) : r_crc;

  always @(posedge clk)
    if (!rst_n) begin r_prev <= 1'b1; r_err <= 1'b0; r_ones <= 4'd0; r_n <= 6'd0; r_byte <= 8'd0; r_crc <= 5'h1F; end
    else        begin r_prev <= prev; r_err <= err;  r_ones <= ones; r_n <= n;    r_byte <= byt;  r_crc <= crc;   end

  wire pushes = (state == P1) || (state == P2) || (state == P3) || (state == P4) || (state == ST);

  initial assume (!rst_n);
  always @(posedge clk) begin
    if (f_past && $past(rst_n)) begin
      // a byte is delivered exactly on entering the push states
      assert ($past(rx_push) == (f_executed && pushes));
      if (f_executed && pushes && state != ST) assert ($past(rx_data) == byt);
      if (f_executed && state == ST) assert ($past(rx_data) == {6'd0, err, crc == 5'b01100});
      // the engine's receive state is the monitor's
      assert (rx_o == byt);
      assert (rx_state_o[0] == prev);
      assert (rx_state_o[5:2] == ones);
      assert (rx_state_o[21:6] == {11'd0, crc});
      assert (rx_state_o[22] == err);
      // packets start on a K
`ifdef EOP
      if (f_executed && state == HALF) assert (f_level2);
      // the status byte waits for the end of packet
      if (f_executed && state == ST) assert (!f_level && !f_level2);
`else
      if (f_executed && state == HALF) assert (!f_level);
`endif
      // where in the packet each state is
      assert (state <= ST);
      case (state)
        IDLE: assert (n == 0);
        HALF: assert (n == 0 && c0 == 8);
        SYNC: assert (c0 <= 8 && n + c0 == 8);
        P1:   assert (n == 8 && c0 == 8);
        PID:  assert (c0 <= 8 && n + c0 == 16);
        P2:   assert (n == 16 && c0 == 8);
        D1:   assert (c0 <= 8 && n + c0 == 24);
        P3:   assert (n == 24 && c0 == 8);
        D2:   assert (c0 <= 8 && n + c0 == 32);
        P4:   assert (n == 32 && c0 == 0);
`ifdef EOP
        EOPW: assert (n == 32);
        ST:   assert (n == 32 || n <= 24);      // or SE0 came early, in the first field byte: a handshake
`else
        ST:   assert (n == 32);
`endif
        default: ;
      endcase
    end
    if (f_past && !$past(rst_n)) assert (state == IDLE && n == 0 && rx_o == 0 && byt == 0 && crc == 5'h1F && !err);
  end
endmodule
