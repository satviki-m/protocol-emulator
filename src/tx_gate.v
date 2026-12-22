// tx_gate: the one place that decides whether the protocol detector's bus may be driven (docs/autodetect.md, section 6).
//
// The bus is the two observed pins, P11 (uio[0]) and P12 (uio[1]). While the detector is on they are inputs, except that
// a pad may be pulled LOW when every safeguard holds:
//   1. a stored signature matched, and its protocol may send on this pad          (tx_pads)
//   2. 31 good frames in a row have been seen, and no bad one since               (confirmed)
//   3. the transmit-enable pin P2 is high, and has been low at some time since reset
//   4. the pad's output value is 0, so it can never drive high.
// It opens only when the bus has been quiet (ready), so that a transmission does not start in the middle of another.
// While the detector is off the pads belong to the host, as if this block were not there.
`default_nettype none
module tx_gate (
    input  wire       clk,
    input  wire       rst_n,
    input  wire       enable_pin,      // P2, as it comes off the pad
    input  wire       auto_on,         // the detector is on
    input  wire [1:0] tx_pads,         // which pads the matched protocol may pull; 0 for anything not known
    input  wire       confirmed,
    input  wire       ready,           // the bus is quiet
    input  wire [1:0] eng_oe,          // what the pin matrix asks of the two pads
    input  wire [1:0] eng_out,
    output wire [1:0] pad_oe,
    output wire [1:0] pad_out,
    output wire [1:0] request,         // the engines want to pull these pads low
    output wire       allowed          // the gate is open
);
  reg [1:0] enable_sync;
  reg       seen_low, open;
  wire      may = tx_pads != 2'b00 && confirmed && seen_low && enable_sync[1] && enable_pin;

  always @(posedge clk) begin
    if (!rst_n) begin
      enable_sync <= 2'b11;  seen_low <= 1'b0;  open <= 1'b0;       // 11: a pin left high is never "seen low"
    end else begin
      enable_sync <= {enable_sync[0], enable_pin};
      if (!enable_sync[1]) seen_low <= 1'b1;
      if (!may)       open <= 1'b0;
      else if (ready) open <= 1'b1;
    end
  end

  assign allowed = auto_on && open && may;
  assign request = eng_oe & ~eng_out;
  assign pad_oe  = auto_on ? (request & tx_pads & {2{allowed}}) : eng_oe;
  assign pad_out = auto_on ? 2'b00 : eng_out;
endmodule
