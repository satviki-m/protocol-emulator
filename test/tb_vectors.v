// Testbench of the random tests. Two ways to use it:
//   * on its own (test/run_random.py): reads one input vector per clock from +vectors=FILE, writes the pins to +out=FILE
//   * under cocotb (test/test_random.py), with EXTERNAL defined: only the chip and the initial values
// The registers that the hardware never resets (the tables, the FIFO storage, the SPI shifters) start at 0 here, so the
// simulation has no unknown values; test/chip_model.py starts them the same way.
`default_nettype none
`timescale 1ns / 1ps

module tb_vectors ();
  reg clk;
  reg rst_n;
  reg ena;
  reg [7:0] ui_in;
  reg [7:0] uio_in;
  wire [7:0] uo_out, uio_out, uio_oe;

  tt_um_protocol_emulator user_project (
      .ui_in(ui_in), .uo_out(uo_out), .uio_in(uio_in), .uio_out(uio_out), .uio_oe(uio_oe),
      .ena(ena), .clk(clk), .rst_n(rst_n));

`ifdef COVERAGE
  event cov_dump;                        // test/coverage_icarus.py: the instrumented modules report on this
`endif

  integer i;
  initial begin
    #0;
    user_project.host.in_shift = 0;
    user_project.host.out_shift = 0;
    user_project.host.addr = 0;
    user_project.host.wdata = 0;
    user_project.detector.measure.unit_r = 0;   // registers 0x2C..0x2E: cleared only when a detection starts
    for (i = 0; i < 32; i = i + 1) begin
      user_project.engines[0].blk.table_store.words[i] = 0;
      user_project.engines[1].blk.table_store.words[i] = 0;
    end
    for (i = 0; i < 8; i = i + 1) begin
      user_project.engines[0].blk.long_queue.tx_fifo.front.mem[i] = 0;
      user_project.engines[0].blk.rx_fifo.mem[i] = 0;
      user_project.engines[0].blk.rx_fifo.mem[i + 8] = 0;
      user_project.engines[1].blk.short_queue.tx_fifo.mem[i] = 0;
      user_project.engines[1].blk.rx_fifo.mem[i] = 0;
      user_project.engines[1].blk.rx_fifo.mem[i + 8] = 0;
    end
  end

`ifndef EXTERNAL
  reg [8*512-1:0] vectors, out;
  integer fin, fout, r, ui, uio;
  initial begin
    if (!$value$plusargs("vectors=%s", vectors) || !$value$plusargs("out=%s", out)) begin
      $display("need +vectors= and +out="); $finish;
    end
    fin = $fopen(vectors, "r");
    fout = $fopen(out, "w");
    clk = 0; ena = 1;
    while ($fscanf(fin, "%h %h %h", r, ui, uio) == 3) begin
      rst_n = r; ui_in = ui; uio_in = uio;
      #5 $fwrite(fout, "%h %h %h\n", uo_out, uio_out, uio_oe);
      clk = 1;
      #5 clk = 0;
    end
    $fclose(fout);
`ifdef COVERAGE
    -> cov_dump;
    #1;
`endif
    $finish;
  end
`endif
endmodule
