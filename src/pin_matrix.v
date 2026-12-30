// pin_matrix: connects engine signals to the chip's 19 protocol pins.
//
// Pin numbers (as in info.yaml):  P0..P4   = ui_in[3..7]   inputs only
//                                 P5..P10  = uo_out[2..7]  outputs only
//                                 P11..P18 = uio[0..7]     inputs or outputs
// Each engine has three output signals (line, sck, cs_n) and one input (in). The host gives every signal a pin
// number; 31 (or anything above 18) means "not connected". An input that names P5..P10 reads what the chip drives on
// that pin, which lets one engine watch another engine's output (a shared flag). If two signals pick the same pin the one with the
// lower index wins (engine 0 line, engine 0 sck, engine 0 cs_n, engine 1 line, ...).
// Open drain (per engine, for I2C and similar): a 1 on `line` or `sck` releases the pin instead of driving it high.
// That only works on the bidirectional pins P11..P18; on P5..P10 a 1 is simply driven.
`default_nettype none
module pin_matrix #(
    parameter N = 2
) (
    input  wire [N*3*5-1:0] out_pin,       // pin number for each engine's (line, sck, cs_n), 5 bits each
    input  wire [N*3-1:0]   out_val,       // current value of each of those signals
    input  wire [N-1:0]     out_en,        // engine enabled and selected: its outputs may drive pins
    input  wire [N-1:0]     out_od,        // open-drain mode
    input  wire [N*10-1:0]  in_pin,        // pin numbers each engine reads its two inputs from (input 1, then input 2)
    output wire [N*2-1:0]   in_val,        // what each engine reads
    input  wire [N*5-1:0]   select_pin,    // pin that selects each engine when it is low
    output wire [N-1:0]     deselect,      // that pin is high: the engine must rest
    // chip pins
    input  wire [4:0]       pins_in_low,   // P0..P4
    input  wire [7:0]       uio_in,        // P11..P18
    output wire [5:0]       pins_out_mid,  // P5..P10
    output wire [7:0]       uio_out,
    output wire [7:0]       uio_oe
);
  localparam K = N * 3;                    // number of output signals

  // value seen on each pin number 0..18. P5..P10 are output-only pins: an engine that reads one sees the value the chip
  // drives there, so one engine's output can be another engine's input (a flag between engines, no wires needed).
  wire [18:0] pin_level = {uio_in, pins_out_mid, pins_in_low};

  genvar e, p;
  generate
    for (e = 0; e < N; e = e + 1) begin : read_side
      wire [4:0] sel1 = in_pin[e*10 +: 5];
      wire [4:0] sel2 = in_pin[e*10+5 +: 5];
      assign in_val[e*2]   = (sel1 <= 5'd18) ? pin_level[sel1] : 1'b1;      // unconnected input reads 1 (idle high)
      assign in_val[e*2+1] = (sel2 <= 5'd18) ? pin_level[sel2] : 1'b1;
      wire [4:0] pin = select_pin[e*5 +: 5];
      assign deselect[e]   = (pin <= 5'd18) && pin_level[pin];              // no select pin: always selected
    end

    for (p = 5; p <= 18; p = p + 1) begin : write_side
      reg drive;                           // some enabled signal selected this pin
      reg value;                           // ...and this is its value
      /* verilator lint_off UNUSEDSIGNAL */
      reg open_drain;
      /* verilator lint_on UNUSEDSIGNAL */
      integer k;
      always @* begin
        drive = 1'b0; value = 1'b0; open_drain = 1'b0;
        for (k = K - 1; k >= 0; k = k - 1)  // loop downwards so the lowest index is applied last and wins
          if (out_en[k/3] && out_pin[k*5 +: 5] == p) begin
            drive      = 1'b1;
            value      = out_val[k];
            open_drain = out_od[k/3] && (k % 3 != 2);   // cs_n is never open drain
          end
      end
      if (p <= 10) begin : mid
        assign pins_out_mid[p-5] = drive && value;
      end else begin : bidir
        assign uio_out[p-11] = drive && !open_drain && value;
        assign uio_oe[p-11]  = drive && !(open_drain && value);
      end
    end
  endgenerate
endmodule
