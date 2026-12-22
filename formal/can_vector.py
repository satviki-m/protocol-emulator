#!/usr/bin/env python3
"""The frame the CAN cover harnesses send, from the reference model sw/model/can_frame.py. Writes a Verilog header."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sw", "model"))
import can_frame  # noqa: E402

IDENT, DATA = 0x123, [0xA5]
bits, wire = can_frame.frame(IDENT, DATA)
header = bits[:19 + 8 * len(DATA)]                              # what the host hands the transmitter (no CRC)
header += [0] * (-len(header) % 8)
host = [len(DATA)] + can_frame.pack_bytes(header)

with open(sys.argv[1], "w") as f:
    f.write("// written by formal/can_vector.py: identifier 0x%03X, data %s\n" % (IDENT, DATA))
    f.write("localparam integer HOST_N = %d;\n" % len(host))
    f.write("localparam [%d:0] HOST = {%s};          // byte i in bits [8i +: 8]\n"
            % (8 * len(host) - 1, ", ".join("8'h%02X" % b for b in reversed(host))))
    f.write("localparam integer WIRE_N = %d;\n" % len(wire))
    f.write("localparam [%d:0] WIRE = %d'b%s;          // bit i is the i-th bit on the bus\n"
            % (len(wire) - 1, len(wire), "".join(str(b) for b in reversed(wire))))
