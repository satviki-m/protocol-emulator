#!/usr/bin/env python3
"""Reference model of a CAN 2.0A standard data frame on the wire (written from the CAN rules, not from the RTL).

frame(identifier, data) gives the logical bits from SOF to the end of the CRC, and the stuffed bit stream on the bus
(0 = dominant, 1 = recessive). Stuffing: after 5 equal bits a bit of the opposite value is inserted; the stuff bit
counts as the first bit of the next run.
"""


def crc15(bits):
    crc = 0
    for b in bits:
        top = ((crc >> 14) & 1) ^ b
        crc = (crc << 1) & 0x7FFF
        if top:
            crc ^= 0x4599
    return crc


def msb_first(value, n):
    return [(value >> i) & 1 for i in range(n - 1, -1, -1)]


def frame(identifier, data, rtr=0, dlc=None):
    """rtr=1 is a remote frame; dlc defaults to len(data) and may differ (remote frames, or 9..15 for 8 bytes)."""
    bits = [0] + msb_first(identifier, 11) + [rtr, 0, 0] + msb_first(len(data) if dlc is None else dlc, 4)
    for byte in data:
        bits += msb_first(byte, 8)
    bits += msb_first(crc15(bits), 15)
    return bits, stuff(bits)


def stuff(bits):
    """The bits as sent on the bus, with a stuff bit after every 5 equal bits."""
    wire, last, run = [], None, 0
    for b in bits:
        wire.append(b)
        run = run + 1 if b == last else 1
        last = b
        if run == 5:
            wire.append(1 - b)
            last, run = 1 - b, 1
    return wire


def pack_bytes(bits):
    """Pack MSB first into full bytes; a last partial byte keeps its bits in the low positions."""
    out = []
    for i in range(0, len(bits), 8):
        chunk = bits[i:i + 8]
        v = 0
        for b in chunk:
            v = (v << 1) | b
        out.append(v)
    return out


if __name__ == "__main__":
    bits, wire = frame(0x123, [0xA5])
    print(len(bits), "logical bits,", len(wire), "on the wire,", [hex(b) for b in pack_bytes(bits)])
