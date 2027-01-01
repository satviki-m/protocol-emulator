#!/usr/bin/env python3
"""The frames formal/can_rx_ack sends through the receiver, from the reference model sw/model/can_frame.py (written from
the CAN rules, not from the RTL). Writes a Verilog header with four bus waveforms, SOF to the end of the CRC field:
  GOOD      a good frame whose CRC ends in 5 dominant bits, so a stuff bit comes between the CRC and the delimiter
  PLAIN     a good frame with no stuff bit before the delimiter
  BADCRC    PLAIN with one CRC bit flipped (and stuffed correctly: a CRC error, not a stuff error)
  STUFFEND  GOOD with a dominant bit where the stuff bit after the CRC is due: a stuff error at the delimiter's place
Usage: frames.py OUT.vh"""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "sw", "model"))
import can_frame  # noqa: E402


def ends_in_stuff(ident):
    bits, wire = can_frame.frame(ident, [])
    return wire[-6:] == [0, 0, 0, 0, 0, 1] and len(wire) == len(can_frame.stuff(bits[:-1])) + 2


good_id = next(i for i in range(0x100, 0x800) if ends_in_stuff(i))
plain_id = next(i for i in range(0x123, 0x800) if len(set(can_frame.frame(i, [])[0][-5:])) == 2)   # no stuff bit at the end
_, good = can_frame.frame(good_id, [])
plain_bits, plain = can_frame.frame(plain_id, [])
bad_bits = list(plain_bits)
bad_bits[-8] ^= 1
badcrc = can_frame.stuff(bad_bits)
stuffend = good[:-1] + [0]
assert can_frame.crc15(bad_bits[:-15]) != int("".join(map(str, bad_bits[-15:])), 2)

with open(sys.argv[1], "w") as f:
    f.write("// written by formal/can_rx_ack/frames.py: identifiers 0x%03X (GOOD, STUFFEND) and 0x%03X (PLAIN, BADCRC),"
            " no data\n" % (good_id, plain_id))
    for name, wire in (("GOOD", good), ("PLAIN", plain), ("BADCRC", badcrc), ("STUFFEND", stuffend)):
        f.write("localparam integer %s_N = %d;\n" % (name, len(wire)))
        f.write("localparam [%d:0] %s = %d'b%s;          // bit i is the i-th bit on the bus\n"
                % (len(wire) - 1, name, len(wire), "".join(str(b) for b in reversed(wire))))
