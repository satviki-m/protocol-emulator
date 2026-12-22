// byte_fifo against a counter of what is in it, and one followed byte.
// The flags must hold wherever the pointers are: once they wrapped, `full` was once never set and pushes overwrote.
`default_nettype none
module fifo_proof (input wire clk);
  (* anyseq *) wire       rst_n, clear, push, pop, follow;
  (* anyseq *) wire [7:0] din;
  wire [7:0] dout;
  wire       empty, full, overflow;
  wire [3:0] level;
  byte_fifo dut (.clk(clk), .rst_n(rst_n), .clear(clear), .push(push), .din(din), .pop(pop), .dout(dout), .empty(empty),
                 .full(full), .level(level), .overflow(overflow));

  reg [3:0] count;                 // bytes that must be inside
  reg       lost;                  // a push has been refused since the last clear
  wire      in  = push && count != 4'd8;
  wire      out = pop && count != 4'd0;
  initial assume (!rst_n);
  always @(posedge clk)
    if (!rst_n || clear) begin
      count <= 0; lost <= 1'b0;
    end else begin
      count <= count + {3'd0, in} - {3'd0, out};
      if (push && count == 4'd8) lost <= 1'b1;
    end

  reg f_past = 1'b0;
  always @(posedge clk) begin
    f_past <= 1'b1;
    if (f_past) begin
      assert (count <= 4'd8);
      assert (level == count);
      assert (empty == (count == 4'd0));
      assert (full == (count == 4'd8));
      assert (overflow == lost);
    end
  end

`ifdef DATA
  // follow any one accepted byte: it comes out unchanged when the bytes ahead of it have gone
  reg       following = 1'b0;
  reg [3:0] ahead;
  reg [7:0] byte_followed;
  always @(posedge clk)
    if (!rst_n || clear) following <= 1'b0;
    else if (!following && follow && in) begin
      following <= 1'b1; byte_followed <= din; ahead <= count - {3'd0, out};
    end else if (following && out) begin
      if (ahead == 0) following <= 1'b0;
      else ahead <= ahead - 4'd1;
    end
  always @(posedge clk) if (following && ahead == 0) assert (dout == byte_followed);
  // reach a full queue after the write pointer has wrapped below the read pointer (where the pointers must be)
  reg [3:0] wr_ref, rd_ref;
  always @(posedge clk)
    if (!rst_n || clear) begin wr_ref <= 0; rd_ref <= 0; end
    else begin wr_ref <= wr_ref + {3'd0, in}; rd_ref <= rd_ref + {3'd0, out}; end
  always @(posedge clk) cover (f_past && count == 4'd8 && wr_ref < rd_ref);
`endif
endmodule
