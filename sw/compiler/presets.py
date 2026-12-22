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


_USB_OUTPUTS = {"pin_line": "D-", "pin_sck": "SE0", "pin_cs": "driver enable (active low)"}
USB_DATA = dict(USB, crc_width=16, crc_poly=0x8005, crc_init=0xFFFF, crc_residue=0x800D)     # data packets use CRC-16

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
    "usb_ls_token_tx_eop": _preset(
        "Send a USB low-speed token with its end of packet (needs a transceiver or gates for D+).", _USB_OUTPUTS,
        """# SETUP to address 0, endpoint 0: SYNC, PID and the address bits, each byte bit-reversed.
engine.send(bytes([0x01, 0xB4, 0x00, 0x00]))        # queue the whole packet BEFORE starting
engine.start()
print("sent")
""", rate=1500000, settings=dict(USB, stuffing=1, nrzi=1), engine=1),
    "usb_ls_packet_tx": _preset(
        "Send a USB low-speed handshake or data packet (needs a transceiver or gates for D+).", _USB_OUTPUTS,
        """# an ACK: 0 (a handshake), SYNC, PID, each byte bit-reversed. A data packet starts with 1 + the number of data
# bytes, for example DATA0 with the one byte 0x7E: [2, 0x01, 0xC3, 0x7E]
engine.send(bytes([0x00, 0x01, 0x4B]))              # queue it BEFORE starting (8 bytes fit: up to 5 data bytes)
engine.start()
print("sent")
""", rate=1500000, settings=dict(USB_DATA, stuffing=1, nrzi=1), engine=1),
    "can_error_frame": _preset(
        "Watch a CAN bus for error frames (and send one on request).", {"pin_line": "CAN bus"},
        "# engine.send(b\"\\x00\") makes it send an error flag. Received: 1 = another node's, 2 = ours.\n" + _LISTEN,
        rate=500000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, engine=1),
    "uart_rx": _preset(
        "Receive serial data (UART, 8N1).", {"pin_in": "RX"},
        """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    data = engine.read_available()
    if data:                                        # each byte arrives bit-reversed
        print("received", bytes(int("{:08b}".format(b)[::-1], 2) for b in data))
if engine.status()["rx_overflow"]:
    print("some bytes were lost: the 8-byte receive FIFO filled up")
""", rate=115200),
    # the other side makes the clock: a period of 2 allows SCK up to clock/16 (a half period of 4 ticks)
    "spi_peripheral_mode0": _preset(
        "Be an SPI peripheral, mode 0, without chip select. SCK up to 3.75 MHz.",
        {"pin_in": "MOSI", "pin_in2": "SCK", "pin_line": "MISO"},
        "engine.send(b\"\\xa5\")          # the reply to the first byte; SCK must be low and quiet now\n" + _LISTEN,
        ticks=None, settings={"period": 2}),
    # no bit rate: a phase of the program is 24 ticks, so one tick per clock gives the LEDs' timing at 60 MHz
    "ws2812_tx": _preset(
        "Drive WS2812 (NeoPixel) LEDs. Needs a 60 MHz chip clock.", {"pin_line": "LED data in"},
        """# two LEDs, three bytes each in the order green, red, blue: the first red, the second green
engine.send(bytes([0, 32, 0,  32, 0, 0]))       # queue BEFORE starting: a slow host would leave gaps that latch
engine.start()
print("sent")
""", ticks=None, settings={"period": 1}),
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
