#!/usr/bin/env python3
"""Area of small features, each measured as the difference against the unchanged module (or as a stand-alone adder)."""
import os, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "explore"))
from measure import measure

def write(name, text):
    p = f"explore/out/{name}.v"
    open(os.path.join(ROOT, p), "w").write(text)
    return p

def rep(t, a, b):
    if a not in t:
        sys.exit(f"source changed: {a!r}")
    return t.replace(a, b)

def show(label, r, base=None):
    d = f"  (+{r['cells']-base['cells']} cells, +{r['area']-base['area']:.0f} um2)" if base else ""
    print(f"{label:52s} cells {r['cells']:5d}  ff {r['ff']:4d}  area {r['area']:8.0f} um2{d}", flush=True)

os.makedirs(os.path.join(ROOT, "explore/out"), exist_ok=True)
pm = open(os.path.join(ROOT, "src/pin_matrix.v")).read()
v = rep(pm, "wire [18:0] pin_level = {uio_in, pins_out_mid, pins_in_low};",
        "wire [31:0] pin_level = {{(13-N*3){1'b1}}, out_val, uio_in, pins_out_mid, pins_in_low};")
v = rep(v, "(sel1 <= 5'd18) ? pin_level[sel1] : 1'b1", "pin_level[sel1]")
v = rep(v, "(sel2 <= 5'd18) ? pin_level[sel2] : 1'b1", "pin_level[sel2]")
base = measure("pin_matrix", ["src/pin_matrix.v"])
show("pin_matrix today", base)
show("virtual pins 19..24 = engine outputs (no pad used)", measure("pin_matrix", [write("pm_virtual", v)]), base)

# table readback, option A: a second read mux per engine
rb = write("rb_mux", """module rb_mux #(parameter NS=32, W=51, N=2) (input wire clk, input wire [N*NS*W-1:0] tbl, input wire sel,
  input wire [4:0] addr, input wire [2:0] byte_i, output reg [7:0] q);
  reg [N*NS*W-1:0] t_q;  wire [W-1:0] word = tbl[(sel*NS + addr)*W +: W];
  always @(posedge clk) q <= {5'd0, word} >> (byte_i*8);
endmodule""")
# option B: reuse the engine's read mux while the engine is disabled
ENGINE = ["src/tx_pipeline.v", "src/crc_serial.v", "src/stuff_tracker.v", "src/nrzi_encoder.v", "src/rx_pipeline.v",
          "src/bit_destuffer.v", "src/nrzi_decoder.v"]
e0 = measure("engine_slice", ["src/engine_slice.v"] + ENGINE, {"ABITS": 5})
show("engine_slice today", e0)
e1 = measure("engine_slice", ["explore/out/engine_readback.v"] + ENGINE, {"ABITS": 5})
show("readback B: engine part (per engine)", e1, e0)
show("readback B: host byte mux over 2 saved words", measure("m", [write("rb_byte", """module m(input wire [101:0] w, input wire sel,
  input wire [2:0] i, output wire [7:0] q); wire [55:0] x = {5'd0, sel ? w[101:51] : w[50:0]}; assign q = x[i*8 +: 8]; endmodule""")]))
show("readback A: separate host read mux, 2 tables", measure("rb_mux", [rb]))

show("upload XOR checksum (8-bit, over committed words)", measure("m", [write("xsum", """module m(input wire clk, input wire rst_n,
  input wire clr, input wire we, input wire [7:0] d, output reg [7:0] s);
  always @(posedge clk) if (!rst_n || clr) s <= 0; else if (we) s <= {s[6:0], s[7]} ^ d; endmodule""")]))
show("FIFO link: engine A rx -> engine B tx (both ways)", measure("m", [write("link", """module m(input wire [1:0] link,
  input wire [1:0] rx_empty, input wire [1:0] tx_full, input wire [1:0] host_push, input wire [1:0] host_pop,
  input wire [15:0] rx_head, input wire [7:0] host_byte, output wire [1:0] push, output wire [1:0] pop, output wire [15:0] byte_o);
  wire [1:0] move = {link[1] && !rx_empty[1] && !tx_full[0], link[0] && !rx_empty[0] && !tx_full[1]};
  assign push = host_push | {move[0], move[1]};  assign pop = host_pop | move;
  assign byte_o = {link[0] ? rx_head[7:0] : host_byte, link[1] ? rx_head[15:8] : host_byte}; endmodule""")]))
show("state + c0 + c1 readback for 2 engines", measure("m", [write("dbg", """module m(input wire [25:0] s, input wire sel, input wire a,
  output wire [7:0] q); wire [12:0] x = sel ? s[25:13] : s[12:0]; assign q = a ? x[7:0] : {3'd0, x[12:8]}; endmodule""")]))
