// The detector's bus may be driven only with every safeguard (docs/autodetect.md section 6). Any inputs, any time.
`default_nettype none
module tx_gate_proof (input wire clk);
  (* anyseq *) wire       rst_n, enable_pin, auto_on, confirmed, ready;
  (* anyseq *) wire [1:0] tx_pads, eng_oe, eng_out;
  wire [1:0] pad_oe, pad_out, request;
  wire       allowed;
  tx_gate dut (.clk(clk), .rst_n(rst_n), .enable_pin(enable_pin), .auto_on(auto_on), .tx_pads(tx_pads),
               .confirmed(confirmed), .ready(ready), .eng_oe(eng_oe), .eng_out(eng_out), .pad_oe(pad_oe),
               .pad_out(pad_out), .request(request), .allowed(allowed));

  // the gate's own state, connected in the .sby script: the invariants that make the proof inductive
  (* keep *) wire       probe_seen, probe_open;
  (* keep *) wire [1:0] probe_sync;

  wire may = tx_pads != 0 && confirmed && enable_pin;
  reg f_past = 1'b0;
  reg f_low_seen;          // the enable pin has really been low since reset
  reg f_quiet_seen;        // the bus was quiet at some time since the conditions last started to hold
  initial assume (!rst_n);
  always @(posedge clk) begin
    f_past <= 1'b1;
    if (!rst_n) begin
      f_low_seen <= 1'b0; f_quiet_seen <= 1'b0;
    end else begin
      if (!enable_pin) f_low_seen <= 1'b1;
      f_quiet_seen <= may && (f_quiet_seen || ready);
    end
  end

  always @(posedge clk) if (f_past && $past(rst_n)) begin
    if (probe_seen || probe_sync != 2'b11) assert (f_low_seen);
    if (probe_open) assert (f_quiet_seen);
  end

  always @(posedge clk) if (f_past && rst_n && $past(rst_n)) begin
    if (auto_on) begin
      assert (pad_out == 2'b00);                                  // never drives high
      assert ((pad_oe & ~tx_pads) == 2'b00);                      // only the pads of the matched protocol
      assert ((pad_oe & ~(eng_oe & ~eng_out)) == 2'b00);          // only when an engine asks to pull low
      if (pad_oe != 0) begin
        assert (confirmed);
        assert (enable_pin);                                      // releasing P2 stops it at once
        assert (f_low_seen);
        assert (f_quiet_seen);
      end
    end else begin
      assert (pad_oe == eng_oe && pad_out == eng_out);            // detector off: not there at all
    end
    cover (auto_on && pad_oe == 2'b11);
  end
endmodule
