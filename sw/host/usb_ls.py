"""Commands for programs/usb_ls_host.sm: whole USB low-speed transactions as lists of bytes for the transmit FIFO.
Works under MicroPython and Python. The engine adds stuffing, NRZI and the end of packet; the CRCs are worked out here."""

SYNC = 0x80
OUT, IN, SETUP = 0xE1, 0x69, 0x2D
DATA0, DATA1 = 0xC3, 0x4B
ACK, NAK, STALL = 0xD2, 0x5A, 0x1E
RECEIVE = [0]                                       # command: wait for a packet
KEEP_ALIVE = [15]                                   # command: an end of packet alone


def reverse(byte):
    """USB sends the least significant bit first, the engine the most significant."""
    result = 0
    for i in range(8):
        result = result << 1 | (byte >> i & 1)
    return result


def crc(value, bits, width, poly):
    """The CRC of the low `bits` bits of `value`, sent least significant bit first, as a number to send the same way."""
    ones = (1 << width) - 1
    state = ones
    for i in range(bits):
        top = state >> (width - 1) & 1
        state = state << 1 & ones
        if top ^ (value >> i & 1):
            state ^= poly
    state ^= ones
    result = 0
    for i in range(width):
        result = result << 1 | (state >> i & 1)
    return result


def packet(*data):
    return [len(data) + 1] + [reverse(b) for b in (SYNC,) + data]


def token(pid, address, endpoint):
    field = address | endpoint << 7
    field |= crc(field, 11, 5, 0x05) << 11
    return packet(pid, field & 0xFF, field >> 8)


def data_packet(pid, data):
    value = 0
    for i, byte in enumerate(data):
        value |= byte << (8 * i)
    check = crc(value, 8 * len(data), 16, 0x8005)
    return packet(pid, *(list(data) + [check & 0xFF, check >> 8]))


def write_transaction(pid, address, endpoint, data, toggle=DATA0):
    """SETUP or OUT: the reply is a handshake."""
    return token(pid, address, endpoint) + data_packet(toggle, data) + RECEIVE


def read_transaction(address, endpoint):
    """IN: the reply is a data packet or a handshake; a good data packet is acknowledged by the engine."""
    return token(IN, address, endpoint) + RECEIVE + packet(ACK)


def parse_reply(received):
    """(pid, data) from the bytes received after a RECEIVE command, the status byte included. pid None: no usable answer.
    After anything but good data, clear the transmit FIFO before the next command: it may still hold an ACK."""
    good = received[-1] == 1                        # CRC16 good, no stuffing error
    body = [reverse(b) for b in received[:-1]]
    if len(body) == 1 and body[0] in (ACK, NAK, STALL):
        return body[0], []
    if good and len(body) >= 3 and body[0] in (DATA0, DATA1):
        return body[0], body[1:-2]
    return None, []
