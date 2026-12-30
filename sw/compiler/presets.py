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
    print("some bytes were lost: the receive queue filled up")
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

# one bit of CRC is a parity bit; odd parity: crc_invert=1 to send, crc_residue=1 to receive
PARITY = {"crc_width": 1, "crc_poly": 1, "crc_init": 0, "crc_residue": 0, "crc_invert": 0}

_SPI_LONG_DEMO = """engine.start()
def exchange(message):                             # chip select stays low from the first byte to the last
    answer = b""
    for i in range(0, len(message), 15):
        part = message[i:i + 15]
        engine.send(bytes([len(part)]) + part)
        answer += engine.read(len(part))
    engine.send(bytes([0]))                        # end of the message
    return answer
print("received", list(exchange(bytes([0x9F, 0, 0, 0]))))      # flash memory: read the identification
"""

PRESETS = {
    "uart_tx": _preset(
        "Send serial text (UART, 8N1).", {"pin_line": "TX"},
        'engine.start()\nengine.send(b"Hello from the protocol emulator\\r\\n")\nprint("sent")\n', rate=115200),
    "spi_master_mode0": _preset(
        "SPI master, mode 0: send a byte and read the answer.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        'engine.start()\nengine.send(b"\\x9f")\nprint("received", list(engine.read(1)))\n',
        rate=1000000, master=True),
    "spi_master_mode1": _preset(
        "SPI master, mode 1: send a byte and read the answer.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        'engine.start()\nengine.send(b"\\x9f")\nprint("received", list(engine.read(1)))\n',
        rate=1000000, master=True),
    **{f"spi_master_long_mode{mode}": _preset(
        f"SPI master, mode {mode}, for messages of any length to one device.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        _SPI_LONG_DEMO, rate=1000000, master=True) for mode in range(4)},
    "spi_peripheral_mode1": _preset(
        "Be an SPI peripheral, mode 1, with or without chip select. SCK up to 3.75 MHz.",
        {"pin_in": "MOSI", "pin_in2": "SCK", "pin_line": "MISO", "pin_select": "CS"},
        "engine.send(b\"\\xa5\")          # the reply to the first byte; SCK must be low and quiet now\n" + _LISTEN,
        ticks=None, settings={"period": 2}),
    "spi_master_mode2": _preset(
        "SPI master, mode 2: send a byte and read the answer.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        'engine.start()\nengine.send(b"\\x9f")\nprint("received", list(engine.read(1)))\n',
        rate=1000000, master=True),
    "spi_peripheral_mode2": _preset(
        "Be an SPI peripheral, mode 2, with or without chip select. SCK up to 3.75 MHz.",
        {"pin_in": "MOSI", "pin_in2": "SCK", "pin_line": "MISO", "pin_select": "CS"},
        "engine.send(b\"\\xa5\")          # the reply to the first byte; SCK must be high and quiet now\n" + _LISTEN,
        ticks=None, settings={"period": 2}),
    "spi_master_mode3": _preset(
        "SPI master, mode 3: send a byte and read the answer.",
        {"pin_line": "MOSI", "pin_sck": "SCK", "pin_cs": "CS", "pin_in": "MISO"},
        'engine.start()\nengine.send(b"\\x9f")\nprint("received", list(engine.read(1)))\n',
        rate=1000000, master=True),
    "spi_peripheral_mode3": _preset(
        "Be an SPI peripheral, mode 3, with or without chip select. SCK up to 3.75 MHz.",
        {"pin_in": "MOSI", "pin_in2": "SCK", "pin_line": "MISO", "pin_select": "CS"},
        "engine.send(b\"\\xa5\")          # the reply to the first byte; SCK must be high and quiet now\n" + _LISTEN,
        ticks=None, settings={"period": 2}),
    "i2c_master_write1": _preset(
        "I2C master: write one byte. Needs pull-up resistors on SDA and SCL.", _I2C_PINS, _I2C_DEMO,
        rate=100000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, master=True),
    "i2c_master_arb": _preset(
        "I2C master: write one byte, backing off if another master wins the bus.", _I2C_PINS, _I2C_DEMO,
        rate=100000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, master=True),
    "i2c_target": _preset(
        "I2C target at address 0x42: receives the bytes a master writes and acknowledges them. Needs pull-up resistors.",
        {"pin_line": "SDA", "pin_in2": "SCL"}, _LISTEN, ticks=None,
        settings={"period": 6, "open_drain": 1, "match": 0x42 << 1, "mask": 0xFE}, same={"pin_in": "pin_line"}),
    "can_frame_tx": _preset(
        "Send CAN frames, each as soon as the bus is free; one that loses arbitration is sent again. "
        "Needs a shared bus or a CAN transceiver.", {"pin_line": "CAN bus"},
        """# identifier 0x123 with the one data byte 0xA5: first the number of data bytes, then the frame bits packed MSB first.
engine.send(bytes([0x01, 0x12, 0x30, 0x34, 0xA0]))     # queue the whole frame before starting
engine.start()
result = b"\\x02"
while result == b"\\x02":                               # lost arbitration: the chip sends it again by itself
    result = engine.read(1)
print({b"\\x00": "acknowledged", b"\\x01": "not acknowledged"}.get(result, "no result"))
""", rate=500000, settings=dict(CAN, stuffing=1, open_drain=1, pulse_timeout=88), same={"pin_in": "pin_line"}),
    "can_frame_rx": _preset(
        "Receive CAN frames with exactly one data byte. Does not acknowledge them.", {"pin_in": "CAN bus"},
        _LISTEN, rate=500000, settings=dict(CAN, stuffing=1, resync=1)),
    "can_frame_rx_var": _preset(
        "Receive CAN frames with 0 to 8 data bytes. Does not acknowledge them.", {"pin_in": "CAN bus"},
        _LISTEN, rate=500000, settings=dict(CAN, stuffing=1, resync=1)),
    "can_frame_rx_ack": _preset(
        "Receive CAN frames with 0 to 8 data bytes and acknowledge the good ones. Needs a shared bus or a CAN transceiver.",
        {"pin_line": "CAN bus"},
        _LISTEN, rate=500000, settings=dict(CAN, stuffing=1, resync=1, open_drain=1), same={"pin_in": "pin_line"}),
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
    "usb_ls_host": _preset(
        "Be a USB low-speed host: whole SETUP, OUT and IN transactions (needs a transceiver or gates for D+).",
        dict(_USB_OUTPUTS, pin_in="D-", pin_in2="D+"),
        """# Read from endpoint 1 of device 0: an IN token, the reply, and an ACK that the engine sends if the reply is good.
# sw/host/usb_ls.py makes these bytes, also for SETUP and OUT.
engine.send(bytes([4, 0x01, 0x96, 0x01, 0x05, 0, 2, 0x01, 0x4B]))     # the whole transaction, BEFORE starting
engine.start()
print("PID, data and status", list(engine.read(12, timeout_ms=10)))
""", rate=1500000, settings=dict(USB_DATA, stuffing=1, nrzi=1, resync=1, pulse_timeout=144)),
    # one tick per clock: a bit is 6 clocks at 60 MHz
    "eth_10base_t_tx": _preset(
        "Send 10BASE-T Ethernet link pulses and frames. Needs a 60 MHz clock, a line driver and a transformer.",
        {"pin_sck": "TD+", "pin_cs": "TD-", "pin_line": "nothing (scratch pin P5 to P10, leave open)"},
        """# One broadcast frame with 8 bytes of data, then link pulses, one every 16 ms (the link light of the other side comes
# on). sw/host/ethernet.py makes the bytes of a frame.
import binascii
body = b"\\xff" * 6 + b"\\x02\\x00\\x00\\x00\\x00\\x01" + b"\\x88\\xb5" + b"EMULATOR" + bytes(38)
check = binascii.crc32(body) & 0xFFFFFFFF
engine.send(b"\\x01" + body + bytes([check >> 8 * i & 0xFF for i in range(4)]) + b"\\x00")      # BEFORE starting
engine.start()
for _ in range(200):
    start = time.ticks_ms()
    while time.ticks_diff(time.ticks_ms(), start) < 16:
        pass
    engine.send(b"\\x00")
print("done")
""", ticks=None, settings={"period": 1}, same={"pin_in": "pin_line"}),
    "can_error_frame": _preset(
        "Watch a CAN bus for error frames (and send one on request).", {"pin_line": "CAN bus"},
        "# engine.send(b\"\\x00\") makes it send an error flag. Received: 1 = another node's, 2 = ours.\n" + _LISTEN,
        rate=500000, settings={"open_drain": 1}, same={"pin_in": "pin_line"}, engine=1),
    "uart_tx_2stop": _preset(
        "Send serial text with two stop bits (UART, 8N2).", {"pin_line": "TX"},
        'engine.start()\nengine.send(b"Hello from the protocol emulator\\r\\n")\nprint("sent")\n', rate=115200),
    "uart_tx_parity": _preset(
        "Send serial text with even parity (UART, 8E1). Odd parity: crc_invert=1.", {"pin_line": "TX"},
        """def reverse(data):                                 # this program takes each byte bit-reversed
    return bytes(sum((b >> i & 1) << (7 - i) for i in range(8)) for b in data)
engine.start()
engine.send(reverse(b"Hello from the protocol emulator\\r\\n"))
print("sent")
""", rate=115200, settings=PARITY),
    "uart_rx_parity": _preset(
        "Receive serial data with even parity (UART, 8E1). Odd parity: crc_residue=1.", {"pin_in": "RX"},
        """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    data = engine.read_available()
    if data:                                        # each byte arrives bit-reversed
        print("received", bytes(sum((b >> i & 1) << (7 - i) for i in range(8)) for b in data))
if engine.status()["rx_overflow"]:
    print("some bytes were lost: the receive queue filled up")
""", rate=115200, settings=PARITY),
    "uart_rx": _preset(
        "Receive serial data (UART, 8N1).", {"pin_in": "RX"},
        """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    data = engine.read_available()
    if data:                                        # each byte arrives bit-reversed
        print("received", bytes(sum((b >> i & 1) << (7 - i) for i in range(8)) for b in data))
if engine.status()["rx_overflow"]:
    print("some bytes were lost: the receive queue filled up")
""", rate=115200),
    # the other side makes the clock: a period of 2 allows SCK up to clock/16 (a half period of 4 ticks)
    "spi_peripheral_mode0": _preset(
        "Be an SPI peripheral, mode 0, with or without chip select. SCK up to 3.75 MHz.",
        {"pin_in": "MOSI", "pin_in2": "SCK", "pin_line": "MISO", "pin_select": "CS"},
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
    "i2c_master": _preset(
        "I2C master: write and read, any number of bytes. Needs pull-up resistors on SDA and SCL.", _I2C_PINS,
        """engine.start()
# read two bytes from register 0 of device 0x48: START, address, register, START again, address+1, two reads, STOP
engine.send(bytes([1, 2, 0x48 << 1, 2, 0x00, 1, 2, (0x48 << 1) | 1, 3, 4, 0]))
result = engine.read(5)                       # three ACK results (bit 0 = 0: acknowledged), then the two bytes
if len(result) == 5 and not any(r & 1 for r in result[:3]):
    print("read", list(result[3:]))
else:
    print("no answer", list(result))
""", rate=100000, settings={"open_drain": 1}, same={"pin_in": "pin_line", "pin_in2": "pin_sck"}, master=True, ticks=11),
    # fixed timing: the tick periods below are for a 60 MHz chip clock
    "onewire_master": _preset(
        "1-Wire master (reset, read, write). Needs a pull-up resistor and a 60 MHz chip clock.", {"pin_line": "DQ"},
        """def command(*bytes_):
    engine.send(bytes(bytes_))
    return engine.read(1)

def exchange(value):                          # the result arrives bit-reversed
    result = command(1, value)
    return sum((result[0] >> i & 1) << (7 - i) for i in range(8)) if result else None

engine.start()
if command(0) == b"\x01":
    exchange(0x33)                            # READ ROM (one device on the bus)
    print("ROM code", [exchange(0xFF) for i in range(8)])
else:
    print("no device answered the reset")
""", ticks=None, settings={"period": 360, "open_drain": 1}, same={"pin_in": "pin_line"}),
    "ps2_rx": _preset(
        "Receive from a PS/2 keyboard or mouse (5 V device: use level shifting). Needs a 60 MHz chip clock.",
        {"pin_in": "DATA", "pin_in2": "CLOCK"},
        """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    for b in engine.read_available():             # each byte arrives bit-reversed
        print("scan code", hex(sum((b >> i & 1) << (7 - i) for i in range(8))))
""", ticks=None, settings={"period": 600}),
    "ps2_tx": _preset(
        "Send a command to a PS/2 keyboard or mouse (5 V device: use level shifting). Needs a 60 MHz chip clock.",
        {"pin_line": "DATA", "pin_sck": "CLOCK"},
        """engine.start()
command = 0xF4                                      # "start reporting"
ones = sum(command >> i & 1 for i in range(8))
engine.send(bytes([command, 0xFE | (ones + 1) & 1]))      # the command, then its (odd) parity bit
result = engine.read(1)
print("acknowledged" if result and not result[0] & 1 else "no answer from the device")
""", ticks=None, settings={"period": 120, "open_drain": 1}, same={"pin_in": "pin_line", "pin_in2": "pin_sck"}),
    "dali_tx": _preset(
        "Send DALI lighting commands (Manchester). Needs a DALI interface circuit.",
        {"pin_sck": "DALI output", "pin_line": "nothing (scratch pin, leave open)"},
        """engine.start()
engine.send(bytes([0xFF, 0x05]))              # all lamps: go to maximum level
print("sent")
""", ticks=16, rate=1200, same={"pin_in": "pin_line"}),
    "midi_tx": _preset(
        "Send MIDI messages.", {"pin_line": "MIDI out (through the output circuit)"},
        'engine.start()\nengine.send(bytes([0x90, 60, 100]))     # note on, middle C\n'
        'start = time.ticks_ms()\nwhile time.ticks_diff(time.ticks_ms(), start) < 500:\n    pass\n'
        'engine.send(bytes([0x80, 60, 0]))       # note off\nprint("sent")\n', rate=31250),
    "midi_rx": _preset(
        "Receive MIDI messages.", {"pin_in": "MIDI in (from the opto-isolator)"},
        """engine.start()
print("listening for 10 seconds...")
start = time.ticks_ms()
while time.ticks_diff(time.ticks_ms(), start) < 10000:
    for b in engine.read_available():             # each byte arrives bit-reversed
        print("MIDI", hex(sum((b >> i & 1) << (7 - i) for i in range(8))))
""", rate=31250, engine=1),
    "dmx_tx": _preset(
        "Send DMX512 lighting data. Needs an RS-485 driver.", {"pin_line": "DMX data"},
        """engine.start()
levels = [0, 255, 128, 64]                    # the start code, then channels 1..3
# 0 = BREAK, then chunks of up to 15 slots, each with its length in front. Repeat this to refresh the lamps.
engine.send(bytes([0, len(levels)] + levels))
print("sent")
""", rate=250000),
    "nec_tx": _preset(
        "Send an NEC infrared remote-control code. Needs an IR LED with a driver and a 60 MHz chip clock.",
        {"pin_sck": "IR LED driver", "pin_line": "nothing (scratch pin, leave open)"},
        """address, command = 0x04, 0x08
engine.send(bytes([address, address ^ 0xFF, command, command ^ 0xFF]))     # queue BEFORE starting
engine.start()
print("sent")
""", ticks=None, settings={"period": 526}, same={"pin_in": "pin_line"}),
    "jtag_master": _preset(
        "JTAG controller: move through the TAP states and shift registers.",
        {"pin_line": "TDI", "pin_sck": "TCK", "pin_cs": "TMS", "pin_in": "TDO"},
        """def reverse(value, n):                        # results have the first bit on top
    return sum((value >> i & 1) << (n - 1 - i) for i in range(n))

engine.start()
engine.send(bytes([0x85, 0x1F, 0x81, 0x00, 0x83, 0x01]))     # reset, Run-Test/Idle, Shift-DR
idcode = 0
for i in range(4):                            # after reset the data register is IDCODE
    engine.send(bytes([0x48 if i == 3 else 0x08, 0x00]))
    result = engine.read(1)
    if result:
        idcode |= reverse(result[0], 8) << (8 * i)
engine.send(bytes([0x82, 0x01]))              # back to Run-Test/Idle
print("IDCODE", hex(idcode))
""", ticks=4, rate=1000000, same={"pin_in2": "pin_line"}, master=True),
    "servo_tx": _preset(
        "Position an RC servo. Needs a 60 MHz chip clock.", {"pin_sck": "servo signal"},
        """engine.start()
for position in [128] * 50 + [255] * 50:      # about 58 frames a second: the middle, then one end
    engine.send(bytes([position]))
print("done")
""", ticks=None, settings={"period": 117}),
    "hc595_tx": _preset(
        "Set the outputs of a 74HC595 shift-register chain.",
        {"pin_line": "data (SER)", "pin_sck": "shift clock (SRCLK)", "pin_cs": "latch (RCLK)"},
        """engine.start()
engine.send(bytes([2, 0x0F, 0xA5]))           # two bytes, then the latch
print("sent")
""", ticks=4, rate=1000000),
    "hc165_rx": _preset(
        "Read the inputs of a 74HC165 shift-register chain.",
        {"pin_line": "load (SH/LD)", "pin_sck": "clock (CLK)", "pin_in": "serial out (QH)"},
        """engine.start()
engine.send(bytes([2]))                       # a chain of two chips
print("inputs", list(engine.read(2)))
""", ticks=4, rate=1000000),
    "sk6812_tx": _preset(
        "Drive SK6812 LEDs. Needs a 60 MHz chip clock.", {"pin_line": "LED data in"},
        """# two RGB LEDs, three bytes each in the order green, red, blue
engine.send(bytes([0, 32, 0,  32, 0, 0]))       # queue BEFORE starting: a slow host would leave gaps that latch
engine.start()
print("sent")
""", ticks=None, settings={"period": 1}),
    "lin_tx": _preset(
        "Send a LIN bus frame as the master. Needs a LIN transceiver.", {"pin_line": "TXD"},
        """engine.start()
# 0 = break, then a count and that many bytes: sync, identifier 0x23 with its parity bits, two data bytes, checksum
engine.send(bytes([0, 5, 0x55, 0xA3, 0x01, 0x02, 0x59]))
print("sent")
""", rate=19200),
    "manchester_rx": _preset(
        "Receive Manchester code (DALI): data bytes, then 8 at the end of each frame.", {"pin_in": "signal"},
        _LISTEN, ticks=16, rate=1200),
    "swd_master": _preset(
        "Talk SWD to an ARM chip. SWDIO is driven through a 1 k resistor.",
        {"pin_sck": "SWCLK", "pin_line": "SWDIO through a resistor", "pin_in": "SWDIO"},
        """def write(value, n):                          # n bits, LSB first
    for i in range(0, n, 8):
        engine.send(bytes([min(8, n - i), value >> i & 0xFF]))

def read(n):                                  # n bits of at most 8; the first one comes back on top
    engine.send(bytes([0x80 | n]))
    result = engine.read(1)
    return sum((result[0] >> (n - 1 - i) & 1) << i for i in range(n)) if result else 0

engine.start()
write((1 << 56) - 1, 56)                      # line reset
write(0xE79E, 16)                             # switch from JTAG to SWD
write((1 << 56) - 1, 56)
write(0, 8)
write(0xA5, 8)                                # read the ID code register
read(1)
ack = read(3)
value = 0
for i in range(4):
    value |= read(8) << (8 * i)
read(1)                                       # parity
read(1)                                       # turnaround
print("acknowledge", ack, "ID code", hex(value))
""", ticks=4, rate=1000000, same={"pin_in2": "pin_line"}, master=True),
    "i2s_tx": _preset(
        "Play a tone as I2S audio.", {"pin_line": "SD", "pin_sck": "BCK", "pin_cs": "WS"},
        """frame = bytes([0x20, 0, 0x20, 0, 0xE0, 0, 0xE0, 0])     # two stereo samples: high, then low
engine.send(frame)                            # queue whole frames BEFORE starting
engine.start()
for _ in range(2000):
    engine.send(frame)
print("done")
""", ticks=2, rate=1500000),
    "i2s_rx": _preset(
        "Read an I2S microphone.", {"pin_in": "SD", "pin_sck": "BCK", "pin_cs": "WS"},
        _LISTEN, ticks=4, rate=1500000),
    "flag_watch": _preset(
        "Report every time a signal falls from high to low.", {"pin_in": "watched signal"},
        _LISTEN, ticks=None, settings={"period": 2}),
    "servo_rx": _preset(
        "Measure servo or PWM input pulses, one byte per pulse in units of 8 us.", {"pin_in": "signal"},
        """engine.start()
for _ in range(50):
    pulse = engine.read(1, timeout_ms=100)
    if pulse:
        print(pulse[0] * 8, "us")
""", ticks=None, settings={"period": 480}),
    "nec_rx": _preset(
        "Receive an NEC infrared remote control through a receiver module.", {"pin_in": "receiver output"},
        """engine.start()
frame = []
for byte in engine.read(20, timeout_ms=10000):
    if byte == 8 and len(frame) in (0, 4):
        print("received", frame if frame else "repeat")
        frame = []
    else:
        frame.append(sum((byte >> i & 1) << (7 - i) for i in range(8)))      # NEC sends LSB first
""", ticks=None, settings={"period": 2100, "pulse_long": 32, "pulse_timeout": 150, "pulse_rx": 1}),
    "dht_rx": _preset(
        "Read a DHT11 or DHT22 temperature and humidity sensor. Needs a pull-up on the data wire.", {"pin_line": "data"},
        """engine.start()
engine.send(b"\\x00")
r = engine.read(5, timeout_ms=100)
if len(r) == 5 and sum(r[:4]) & 0xFF == r[4]:
    print("raw humidity", list(r[:2]), "temperature", list(r[2:4]))
else:
    print("no answer or bad checksum", list(r))
""", ticks=None, settings={"period": 240, "open_drain": 1, "pulse_long": 12, "pulse_timeout": 50, "pulse_rx": 1}, same={"pin_in": "pin_line"}),
}

# for a program of your own
OTHER_DEMO = """engine.start()
engine.send(b"\\x55")
print("received", list(engine.read(8, timeout_ms=500)))
print(engine.status())
"""
