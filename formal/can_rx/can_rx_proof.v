// Program-level proof: the variable-length CAN receiver (programs/can_frame_rx_var.sm) on the real engine RTL, for any
// input waveform, any tick pattern and every data length.
//
// Spec, counting data bits (stuff bits removed) since the start of the frame: a byte is delivered after bit 8, after
// bit 16, after bit 19, and after every further 8 bits up to 19 + 8*DLC, where DLC is the low 4 bits of the third byte.
// Then exactly 15 CRC bits are taken and the status byte is delivered, at bit 34 + 8*DLC. Every delivered data byte is
// the last 8 data bits received. No data bit is skipped or counted twice.
// (That the bits are de-stuffed and CRC-checked correctly is proved for any program in formal/rx_engine.)
`default_nettype none
`include "table.vh"
module can_rx_proof (
    input wire clk,
    input wire rst_n,
    input wire tick,
    input wire miso,
    input wire resync_en,
    output wire       mon_push,     // the mon_* outputs are for can_rx_cover.v
    output wire [7:0] mon_data,
    output wire [3:0] mon_state
);
  // state numbers, in the order the program lists them
  localparam IDLE = 0, HALF = 1, B1 = 2, P1 = 3, B2 = 4, P2 = 5, B3 = 6, P3 = 7, D = 8, DP = 9, CR = 10, C = 11, ST = 12;

  wire            rx_push;
  wire [7:0]      rx_data, rx_o;
  wire [ABITS-1:0] state;
  wire [3:0]      c0, c1;
  wire [4:0]      dwell_o;
  wire [22:0]     rx_state_o;

  engine_slice #(.ABITS(ABITS)) dut (
      .pulse_long(8'hFF), .pulse_timeout(8'hFF), .pulse_rx(1'b0),
      .clk(clk), .rst_n(rst_n), .tick(tick), .tbl(TABLE), .tx_valid(1'b0), .tx_data(8'd0), .miso(miso), .miso2(1'b1),
      .stuff_en(1'b1), .nrzi_en(1'b0), .stuff_limit(4'd5), .stuff_only_ones(1'b0), .resync_en(resync_en),
      .crc_width(5'd15), .crc_poly(16'h4599), .crc_init(16'h0000), .crc_residue(16'h0000), .crc_invert(1'b0),
      .rx_push(rx_push), .rx_data(rx_data), .state(state), .c0(c0), .c1(c1), .dwell_o(dwell_o), .rx_o(rx_o),
      .rx_state_o(rx_state_o));

  assign mon_push = rx_push;
  assign mon_data = rx_data;
  assign mon_state = state;

  // ---- monitor ----
  reg f_past = 1'b0;
  reg f_executed = 1'b0;          // a state was entered at the previous clock edge (its block op ran)
  reg f_level;                    // the input level that op saw
  reg [3:0] f_run;                // the stuff run length before that op
  always @(posedge clk) begin
    f_past     <= 1'b1;
    f_executed <= rst_n && tick && dwell_o == 0;
    f_level    <= miso;
    f_run      <= rx_state_o[5:2];
  end

  wire receives = (state == B1) || (state == B2) || (state == B3) || (state == D) || (state == C);
  wire data     = f_executed && receives && !(f_run >= 4'd5);    // a data bit (not a stuff bit) arrived

  reg [7:0] r_n, r_byte;          // data bits so far in this frame; the last 8 of them
  reg [3:0] r_dlc;
  wire [7:0] n    = (f_executed && state == IDLE) ? 8'd0 : r_n + {7'd0, data};
  wire [7:0] last = data ? {r_byte[6:0], f_level} : r_byte;
  wire [3:0] dlc  = (f_executed && state == P3) ? rx_o[3:0] : r_dlc;
  always @(posedge clk)
    if (!rst_n) begin r_n <= 8'd0; r_byte <= 8'd0; r_dlc <= 4'd0; end
    else        begin r_n <= n;    r_byte <= last; r_dlc <= dlc;  end

  wire [7:0] end_of_data = 8'd19 + {1'b0, dlc, 3'b000};
  wire [7:0] end_of_crc  = end_of_data + 8'd15;
  wire pushes = (state == P1) || (state == P2) || (state == P3) || (state == DP) || (state == ST);

  initial assume (!rst_n);
  always @(posedge clk) begin
    if (f_past && $past(rst_n)) begin
      // a byte is delivered exactly on entering the five push states, and it holds the last 8 data bits
      assert ($past(rx_push) == (f_executed && pushes));
      if (f_executed && pushes && state != ST) assert ($past(rx_data) == last);
      assert (rx_o == last);

      // where in the frame each state is
      assert (state <= ST);
      case (state)
        IDLE: assert (n == 0);
        HALF: assert (n == 0 && c0 == 8);
        B1:   assert (c0 <= 8 && n + c0 == 8);
        P1:   assert (n == 8 && c0 == 8);
        B2:   assert (c0 <= 8 && n + c0 == 16);
        P2:   assert (n == 16 && c0 == 3);
        B3:   assert (c0 <= 3 && n + c0 == 19);
        P3:   assert (n == 19 && c0 == 8 && c1 == dlc);
        D:    assert (c0 <= 8 && c1 >= 1 && c1 <= dlc && n + c0 + {1'b0, c1 - 4'd1, 3'b000} == end_of_data);
        DP:   assert (c0 == 8 && c1 < dlc && n + {1'b0, c1, 3'b000} == end_of_data);
        CR:   assert (n == end_of_data && c0 == 15);
        C:    assert (c0 <= 15 && n + c0 == end_of_crc);
        ST:   assert (n == end_of_crc);
        default: ;
      endcase
    end
    if (f_past && !$past(rst_n)) assert (state == IDLE && n == 0 && rx_o == 0 && last == 0);
  end
endmodule
