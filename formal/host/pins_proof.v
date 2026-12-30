// Proof: pin_matrix routes as its header says, for every pin assignment and every value. It is combinational, so one
// step covers everything. Reference: for each pin, search the six output signals from the lowest index up and stop at
// the first that is enabled and selects the pin.
`default_nettype none
module pins_proof (
    input wire [29:0] out_pin,
    input wire [5:0]  out_val,
    input wire [1:0]  out_en,
    input wire [1:0]  out_od,
    input wire [19:0] in_pin,
    input wire [9:0]  select_pin,
    input wire [4:0]  pins_in_low,
    input wire [7:0]  uio_in
);
  wire [3:0] in_val;
  wire [1:0] deselect;
  wire [5:0] mid;
  wire [7:0] uio_out, uio_oe;
  pin_matrix #(.N(2)) dut (.out_pin(out_pin), .out_val(out_val), .out_en(out_en), .out_od(out_od), .in_pin(in_pin),
      .in_val(in_val), .select_pin(select_pin), .deselect(deselect), .pins_in_low(pins_in_low), .uio_in(uio_in), .pins_out_mid(mid), .uio_out(uio_out), .uio_oe(uio_oe));

  reg [18:0] drive, value, od;
  integer p, k;
  always @* begin
    drive = 19'd0; value = 19'd0; od = 19'd0;
    for (p = 5; p <= 18; p = p + 1)
      for (k = 0; k < 6; k = k + 1)
        if (!drive[p] && out_en[k >= 3] && out_pin[5*k +: 5] == p) begin
          drive[p] = 1'b1;
          value[p] = out_val[k];
          od[p]    = out_od[k >= 3] && k != 2 && k != 5;          // cs_n always drives
        end
  end
  wire [18:0] level = {uio_in, drive[10:5] & value[10:5], pins_in_low};

  integer i;
  always @* begin
    assert (mid == (drive[10:5] & value[10:5]));                  // P5..P10: undriven pins are low
    for (i = 0; i < 8; i = i + 1) begin                            // P11..P18
      assert (uio_oe[i]  == (drive[11+i] && !(od[11+i] && value[11+i])));   // open drain releases a 1
      assert (uio_out[i] == (drive[11+i] && value[11+i] && !od[11+i]));
    end
    for (i = 0; i < 4; i = i + 1)                                  // inputs: unconnected reads 1
      assert (in_val[i] == ((in_pin[5*i +: 5] <= 5'd18) ? level[in_pin[5*i +: 5]] : 1'b1));
    for (i = 0; i < 2; i = i + 1)                                  // no select pin: never deselected
      assert (deselect[i] == ((select_pin[5*i +: 5] <= 5'd18) ? level[select_pin[5*i +: 5]] : 1'b0));
  end
endmodule
