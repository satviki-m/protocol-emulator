"""Reference model of USB low-speed data packets and handshakes on the wire (written from the USB 2.0 rules, not from
the RTL). Levels are those of the D- line: J = 1, K = 0."""

SYNC = 0x80                                        # sent LSB first: KJKJKJKK
ACK, NAK, STALL, DATA0, DATA1 = 0xD2, 0x5A, 0x1E, 0xC3, 0x4B


def lsb_first(byte):
    return [(byte >> i) & 1 for i in range(8)]


def reverse(byte):
    """The byte the host writes: the emulator sends MSB first."""
    return int(f"{byte:08b}"[::-1], 2)


def crc16_bits(data):
    """The 16 CRC bits of the data bytes, in wire order."""
    crc = 0xFFFF
    for bit in (b for byte in data for b in lsb_first(byte)):
        feedback = (crc >> 15) ^ bit
        crc = (crc << 1) & 0xFFFF
        if feedback:
            crc ^= 0x8005
    return [((~crc) >> i) & 1 for i in range(15, -1, -1)]


def levels(pid, data=None):
    """One level per bit time from SYNC to the last bit before the end of packet, stuff bits included.
    data None: a handshake (no data, no CRC)."""
    bits = lsb_first(SYNC) + lsb_first(pid)
    if data is not None:
        bits += [b for byte in data for b in lsb_first(byte)] + crc16_bits(data)
    wire, ones = [], 0
    for b in bits:
        wire.append(b)
        ones = ones + 1 if b else 0
        if ones == 6:                              # six ones in a row: a zero is inserted
            wire.append(0)
            ones = 0
    level, result = 1, []
    for b in wire:
        if b == 0:                                 # NRZI: a 0 toggles, a 1 holds
            level ^= 1
        result.append(level)
    return result


# A published data packet (the data stage of a GET_DESCRIPTOR request): payload 80 06 00 01 00 00 40 00, CRC bytes DD 94
assert crc16_bits([0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x40, 0x00]) == lsb_first(0xDD) + lsb_first(0x94)
