"""What each shipped program needs, so that the user only has to choose pins and a speed.

smimage.py applies a preset when the program's `program <name>` line matches. `config` lines and command-line
settings win over it. The values restate the comments at the top of programs/<name>.sm; keep the two in step.

    about     one line for the user
    pins      the pins the program needs: setting -> what to wire there
    same      pins that default to another one (a bus that is both driven and read)
    settings  mode switches, CRC and stuffing rules
    ticks     ticks per bit, from the program's dwell times
    rate      default bit rate (None: the program has no bit rate)
    master    True if the chip generates the clock: a slower speed than asked for is then harmless
    engine    default engine
    demo      Python for the board; `engine` is loaded but not started
"""

CAN = {"stuff_limit": 5, "stuff_only_ones": 0,
       "crc_width": 15, "crc_poly": 0x4599, "crc_init": 0, "crc_residue": 0, "crc_invert": 0}
USB = {"stuff_limit": 6, "stuff_only_ones": 1,
       "crc_width": 5, "crc_poly": 0x05, "crc_init": 0x1F, "crc_residue": 0x0C, "crc_invert": 1}

_LISTEN = """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    data = engine.read_available()
    if data:
        print("received", list(data))
if engine.status()["rx_overflow"]:
    print("some bytes were lost: the 8-byte receive FIFO filled up")
"""


def _preset(about, pins, demo, ticks=8, rate=None, settings=None, same=None, master=False, engine=0):
    return {"about": about, "pins": pins, "demo": demo, "ticks": ticks, "rate": rate, "settings": settings or {},
            "same": same or {}, "master": master, "engine": engine}


_I2C_DEMO = """engine.start()
engine.send(bytes([0x50 << 1]))          # one byte: here, "write to device 0x50"
result = engine.read(1)
print("ACK" if result and not result[0] & 1 else "no ACK")
"""
_I2C_PINS = {"pin_line": "SDA", "pin_sck": "SCL"}

PRESETS = {
    "uart_tx": _preset(
        "Send serial text (UART, 8N1).", {"pin_line": "TX"},
        'engine.start()\nengine.send(b"Hello from the protocol emulator\\r\\n")\nprint("sent")\n', rate=115200),
    "spi_master_mode0": _preset(
        "SPI master, mode 0: send a byte and read the answer.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        'engine.start()\nengine.send(b"\\x9f")\nprint("received", list(engine.read(1)))\n',
        rate=1000000, master=True),
    "i2c_master_write1": _preset(
        "I2C master: write one byte. Needs pull-up resistors on SDA and SCL.", _I2C_PINS, _I2C_DEMO,
        rate=100000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, master=True),
    "i2c_master_arb": _preset(
        "I2C master: write one byte, backing off if another master wins the bus.", _I2C_PINS, _I2C_DEMO,
        rate=100000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, master=True),
    "can_frame_tx": _preset(
        "Send a CAN frame. Needs a shared bus or a CAN transceiver.", {"pin_line": "CAN bus"},
        """# identifier 0x123 with the one data byte 0xA5: first the number of data bytes, then the frame bits packed MSB first.
engine.send(bytes([0x01, 0x12, 0x30, 0x34, 0xA0]))     # queue the whole frame BEFORE starting
engine.start()
result = engine.read(1)
print({b"\\x00": "acknowledged", b"\\x01": "not acknowledged", b"\\x02": "lost arbitration"}.get(result, "no result"))
""", rate=500000, settings=dict(CAN, stuffing=1, open_drain=1), same={"pin_in": "pin_line"}),
    "can_frame_rx": _preset(
        "Receive CAN frames with exactly one data byte. Does not acknowledge them.", {"pin_in": "CAN bus"},
        _LISTEN, rate=500000, settings=dict(CAN, stuffing=1, resync=1)),
    "can_frame_rx_var": _preset(
        "Receive CAN frames with 0 to 8 data bytes. Does not acknowledge them.", {"pin_in": "CAN bus"},
        _LISTEN, rate=500000, settings=dict(CAN, stuffing=1, resync=1)),
    "usb_ls_token_rx": _preset(
        "Receive USB low-speed token packets.", {"pin_in": "D-"},
        _LISTEN, rate=1500000, settings=dict(USB, stuffing=1, nrzi=1, resync=1), engine=1),
    "usb_ls_token_rx_eop": _preset(
        "Receive USB low-speed token packets and wait for the end of packet.", {"pin_in": "D-", "pin_in2": "D+"},
        _LISTEN, rate=1500000, settings=dict(USB, stuffing=1, nrzi=1, resync=1), engine=1),
    "usb_ls_token_tx": _preset(
        "Send a USB low-speed token (D- only, no end-of-packet).", {"pin_line": "D-"},
        """# SETUP to address 0, endpoint 0: SYNC, PID and the address bits, each byte bit-reversed.
engine.send(bytes([0x01, 0xB4, 0x00, 0x00]))        # queue the whole packet BEFORE starting
engine.start()
print("sent")
""", rate=1500000, settings=dict(USB, stuffing=1, nrzi=1), engine=1),
    "flag_watch": _preset(
        "Report every time a signal falls from high to low.", {"pin_in": "watched signal"},
        _LISTEN, ticks=None, settings={"period": 2}),
}

# for a program of your own
OTHER_DEMO = """engine.start()
engine.send(b"\\x55")
print("received", list(engine.read(8, timeout_ms=500)))
print(engine.status())
"""
