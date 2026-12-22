#!/usr/bin/env python3
"""Write variants of src/engine_slice.v to explore/out/, by exact text replacement so they follow src/.

  onehot     decode each arc target to one-hot before the priority select (same behaviour)
  lateselect read all three candidate words in parallel, pick one with the conditions last (same behaviour)
  twophase   run block ops, pins and counters one clock after entering a state, from the saved word
             (DIFFERENT behaviour, for timing measurement only, not verified)
  flags      conditions 13 = crc_ok, 14 = stuff error seen (new behaviour on unused codes)
  readback   while the engine is in reset the saved word follows a host-chosen table address (new ports)"""
import os, sys
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SRC = open(os.path.join(ROOT, "src/engine_slice.v"), encoding="utf-8").read()

def rep(text, old, new, count=1):
    n = text.count(old)
    if n != count:
        sys.exit(f"expected {count} of {old!r}, found {n}: src/engine_slice.v changed, update this script")
    return text.replace(old, new)

def cut(text, start, end, new):
    a, b = text.index(start), text.index(end)
    return text[:a] + new + text[b:]

NEXT0 = "  wire [ABITS-1:0] next = cv[a0[ABITS +: 4]]"
READ0 = "  // Read the next state's word:"
READ1 = "      assign nw[b] = |column;\n    end\n"

def onehot():
    t = cut(SRC, NEXT0, READ0, """  wire [NS-1:0] oh0, oh1, oh2;
  wire          c0_hit = cv[a0[ABITS +: 4]], c1_hit = cv[a1[ABITS +: 4]];
  wire [ABITS-1:0] next = c0_hit ? a0[ABITS-1:0] : c1_hit ? a1[ABITS-1:0] : a2[ABITS-1:0];

""")
    return rep(t, "      assign sel[s] = (next == s);\n", """      assign oh0[s] = (a0[ABITS-1:0] == s);
      assign oh1[s] = (a1[ABITS-1:0] == s);
      assign oh2[s] = (a2[ABITS-1:0] == s);
      assign sel[s] = (c0_hit & oh0[s]) | (~c0_hit & c1_hit & oh1[s]) | (~c0_hit & ~c1_hit & oh2[s]);
""")

def lateselect():
    a = SRC.index(READ0); b = SRC.index(READ1) + len(READ1)
    return SRC[:a] + """  wire c0_hit = cv[a0[ABITS +: 4]], c1_hit = cv[a1[ABITS +: 4]];
  wire [W-1:0] w_0, w_1, w_2;
  genvar s, b;
  generate
    for (b = 0; b < W; b = b + 1) begin : read
      wire [NS-1:0] col0, col1, col2;
      for (s = 0; s < NS; s = s + 1) begin : row
        assign col0[s] = tbl[s*W + b] & (a0[ABITS-1:0] == s);
        assign col1[s] = tbl[s*W + b] & (a1[ABITS-1:0] == s);
        assign col2[s] = tbl[s*W + b] & (a2[ABITS-1:0] == s);
      end
      assign w_0[b] = |col0;
      assign w_1[b] = |col1;
      assign w_2[b] = |col2;
    end
""" + "  endgenerate\n  /* verilator lint_off UNUSEDSIGNAL */\n  wire [W-1:0] nw = c0_hit ? w_0 : c1_hit ? w_1 : w_2;\n" + SRC[b:].replace("  endgenerate\n", "", 1)

def twophase():
    t = SRC
    t = rep(t, "wire evaluate = tick && (dwell_cnt == 0);",
            "wire evaluate = tick && (dwell_cnt == 0);\n  reg  entered;\n  always @(posedge clk) entered <= rst_n && evaluate;")
    head, sep, tail = t.partition("  // ---- send_* block ops")
    body, sep2, seq = tail.partition("  initial begin")
    body = body.replace("nw_blk", "cur[3*AW+8 +: 4]").replace("evaluate &&", "entered &&")
    seq = rep(seq, "    end else if (tick) begin\n      if (dwell_cnt != 0) begin",
              "    end else begin\n    if (tick) begin\n      if (dwell_cnt != 0) begin")
    seq = rep(seq, "        dwell_cnt <= nw_dwell;\n", "        dwell_cnt <= nw_dwell;\n      end\n    end\n    if (entered) begin\n")
    for f in ("blk", "pline", "psck", "pcs", "c1op", "cval", "ctr"):
        hi = {"blk": "3*AW+8 +: 4", "pline": "3*AW+2 +: 2", "psck": "3*AW+4 +: 2", "pcs": "3*AW+6 +: 2",
              "c1op": "3*AW+21 +: 3", "cval": "3*AW+17 +: 4", "ctr": "3*AW +: 2"}[f]
        seq = seq.replace("nw_" + f, f"cur[{hi}]")
    seq = rep(seq, "        endcase\n      end\n    end\n    if (rst_n && resync_now)",
              "        endcase\n    end\n    end\n    if (rst_n && resync_now)")
    return head + sep + body + sep2 + seq

def flags():
    t = rep(SRC, "wire [15:0] cv = {3'd0,", "wire rx_crc_ok, rx_err_seen;\n  wire [15:0] cv = {1'b0, rx_err_seen, rx_crc_ok,")
    t = rep(t, "wire rx_valid, rx_bit, rx_err, rx_crc_ok;", "wire rx_valid, rx_bit, rx_err;")
    return rep(t, "  assign rx_state_o =", "  assign rx_err_seen = stuff_error_seen;\n  assign rx_state_o =")

def flagsreg():
    t = flags()
    t = rep(t, "wire rx_crc_ok, rx_err_seen;", "wire rx_crc_ok, rx_err_seen;\n  reg  rx_crc_ok_q;\n  always @(posedge clk) rx_crc_ok_q <= rx_crc_ok;")
    return rep(t, "rx_err_seen, rx_crc_ok,", "rx_err_seen, rx_crc_ok_q,")

# ---- engine_block variants: the engine itself (and so its proofs) is unchanged ----
BLOCK = open(os.path.join(ROOT, "src/engine_block.v"), encoding="utf-8").read()

def block_txreg(t=BLOCK):
    """tx_valid comes from a flip-flop instead of the FIFO pointer compare (a byte is seen one clock later)."""
    t = rep(t, "  byte_fifo tx_fifo (", "  reg        tx_valid_q;\n  wire [3:0] tx_level;\n  always @(posedge clk)\n    tx_valid_q <= rst_n && !fifo_clear && !tx_empty && !(pop && tx_level == 4'd1);\n  byte_fifo tx_fifo (")
    t = rep(t, ".full(tx_full), .level(), .overflow());", ".full(tx_full), .level(tx_level), .overflow());")
    return rep(t, ".tx_valid(!tx_empty)", ".tx_valid(tx_valid_q)")

def block_rxreg(t=BLOCK):
    """The received byte is written into the FIFO one clock after the engine hands it over."""
    t = rep(t, "  byte_fifo rx_fifo (", "  reg       rx_push_q;\n  reg [7:0] rx_data_q;\n  always @(posedge clk) begin rx_push_q <= rx_push && !fifo_clear; rx_data_q <= rx_data; end\n  byte_fifo rx_fifo (")
    return rep(t, ".push(rx_push), .din(rx_data),", ".push(rx_push_q), .din(rx_data_q),")

def block_both():
    return block_rxreg(block_txreg())

def readback():
    t = rep(SRC, "    input  wire            tick,\n", "    input  wire            tick,\n    input  wire [ABITS-1:0] host_addr,  // table word to show while in reset\n    output wire [W-1:0]    host_word,\n")
    t = cut(t, NEXT0, READ0, """  wire [ABITS-1:0] run_next = cv[a0[ABITS +: 4]] ? a0[ABITS-1:0] :
                              cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] : a2[ABITS-1:0];
  wire [ABITS-1:0] next = rst_n ? run_next : host_addr;
  assign host_word = cur;

""")
    return rep(t, "      cur       <= w0;\n", "      cur       <= nw;                // host readback; see below\n")

if __name__ == "__main__":
    out = os.path.join(ROOT, "explore/out")
    os.makedirs(out, exist_ok=True)
    for f in (onehot, lateselect, twophase, flags, flagsreg, readback, block_txreg, block_rxreg, block_both):
        open(os.path.join(out, f"engine_{f.__name__}.v"), "w", encoding="utf-8").write(f())
