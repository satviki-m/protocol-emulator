"""Commands for programs/eth_10base_t_tx.sm: whole Ethernet frames as bytes for the transmit queue of engine 0.
Works under MicroPython and Python. Stop the engine, send the bytes, start it."""
import binascii

LINK_PULSE = b"\x00"                                # command: one is expected every 16 ms or so while nothing is sent
BROADCAST = b"\xff" * 6


def frame(destination, source, ethertype, data):
    """The command that sends one frame. Short data is filled with zeros up to the 46 bytes that Ethernet asks for."""
    if len(destination) != 6 or len(source) != 6 or len(data) > 1500:
        raise ValueError("an address has 6 bytes, a frame at most 1500 bytes of data")
    body = bytes(destination) + bytes(source) + bytes([ethertype >> 8, ethertype & 0xFF]) + bytes(data)
    body += bytes(max(0, 60 - len(body)))
    check = binascii.crc32(body) & 0xFFFFFFFF
    return b"\x01" + body + bytes([check >> 8 * i & 0xFF for i in range(4)]) + b"\x00"      # the last byte is not sent
