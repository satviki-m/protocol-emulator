"""Host library for the protocol emulator chip. Runs under MicroPython (RP2040/RP2350) and CPython.

    chip = Chip(SPITransport(spi, cs))
    engine = chip.engine(0)
    engine.load(load_image("uart_tx.json"))     # made on the PC by sw/compiler/smimage.py
    engine.start()
    engine.send(b"hello")

The register map and the SPI format are defined by src/host_regs.v and src/host_spi_slave.v.
A transport is any object with `transfer(data) -> bytes`: one chip select, `data` out, the same number of bytes in.
"""
import json
import time

# register addresses
ID, STATUS, SEL, CTRL, PER_LO, PER_HI, TBL_STATE, TBL_B0, TBL_COMMIT = 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x0D
PIN_LINE, PIN_SCK, PIN_CS, PIN_IN, TX, RX, FIFO_STATUS, FIFO_CLEAR, TBL_B6, PIN_IN2 = 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17
CRC_WIDTH, CRC_POLY, CRC_INIT, CRC_RESIDUE, CRC_INVERT, STUFF, IRQ_LEVEL = 0x18, 0x19, 0x1B, 0x1D, 0x1F, 0x20, 0x21
PULSE_LONG, PULSE_TIMEOUT, MODE = 0x22, 0x23, 0x24      # the pulse timer; MODE bit 0 is pulse_rx, bit 1 half a clock more per tick
MATCH, MASK = 0x25, 0x26                               # condition rx_match: received byte == MATCH in the MASK bits
PIN_SELECT = 0x27                                      # the engine rests while this pin is high
# the protocol detector's report (docs/autodetect.md, section 5)
AUTO, AUTO_ENTRY, AUTO_FEATURES, AUTO_UNIT, AUTO_FRAME = 0x28, 0x29, 0x2A, 0x2C, 0x2F

CHIP_ID = 0x5E
ENGINES = 2

# CTRL bits
CTRL_ENABLE = 1
CTRL_FLAGS = (("stuffing", 2), ("nrzi", 4), ("open_drain", 8), ("resync", 16))

# FIFO_STATUS bits
TX_EMPTY, TX_FULL, RX_EMPTY, RX_FULL, RX_OVERFLOW = 1, 2, 4, 8, 16

# AUTO bits
AUTO_ON, AUTO_LOADED, AUTO_KNOWN, AUTO_LOST, AUTO_TX_ALLOWED, AUTO_MATCHED, AUTO_ODD, AUTO_BREAK = 1, 2, 4, 8, 16, 32, 64, 128
# the stored signatures in the chip's order, and the feature bits from bit 0 (sw/model/autodetect.py)
SIGNATURE_NAMES = ("NEC infrared", "1-Wire", "I2C", "SPI mode 0", "SPI mode 1", "SPI mode 2", "SPI mode 3", "CAN", "UART",
                   "PS/2", "WS2812", "USB low-speed", "Manchester")
FEATURE_NAMES = ("clocked", "data idles high", "clock idles high", "data changes while clock high",
                 "data changes while clock low", "on a bit grid", "no low over 9 bits", "10-bit frames", "NEC leader",
                 "1-Wire reset", "1-Wire presence", "CAN bit rate", "UART baud rate", "bit stuffing",
                 "line coded", "9 clocks per byte")
# these bits say something else when no input is a clock, and one when an input is
UNCLOCKED_NAMES = {2: "WS2812 cells", 3: "pulses of 1 and 2 units only", 4: "USB line states", 15: "break"}
CLOCKED_NAMES = {13: "11 clocks per burst"}

_COMMON_RESET = {"period": 1, "stuffing": 0, "nrzi": 0, "open_drain": 0, "resync": 0, "irq_level": 1,
                 "pulse_long": 255, "pulse_timeout": 255, "pulse_rx": 0, "match": 0x00, "mask": 0xFF,
                 "pin_line": 31, "pin_sck": 31, "pin_cs": 31, "pin_in": 31, "pin_in2": 31,
                 "pin_select": 31}
# Even engines reset to CAN rules (CRC-15, stuff after 5 equal bits), odd ones to USB (CRC-5, stuff after 6 ones).
_EVEN_RESET = {"stuff_limit": 5, "stuff_only_ones": 0,
               "crc_width": 15, "crc_poly": 0x4599, "crc_init": 0, "crc_residue": 0, "crc_invert": 0}
_ODD_RESET = {"stuff_limit": 6, "stuff_only_ones": 1,
              "crc_width": 5, "crc_poly": 0x05, "crc_init": 0x1F, "crc_residue": 0x0C, "crc_invert": 1}


def reset_settings(engine):
    """The settings engine number `engine` has after a chip reset."""
    settings = dict(_COMMON_RESET)
    settings.update(_ODD_RESET if engine % 2 else _EVEN_RESET)
    return settings


def load_image(path):
    with open(path) as f:
        return json.load(f)


try:
    _ticks_ms, _ticks_diff = time.ticks_ms, time.ticks_diff        # MicroPython
except AttributeError:
    def _ticks_ms():
        return int(time.monotonic() * 1000)

    def _ticks_diff(new, old):
        return new - old


def uart_kind(bit_clocks, seen_break, clock_hz=60000000):
    """MIDI, LIN and DMX512 are a UART on the wire: only the bit rate and the breaks (the line held low for longer than a
    frame) tell them apart. So this is a hint: any other UART may do the same. None: nothing special about it."""
    rate = clock_hz / bit_clocks
    if seen_break and rate < 20620:                                 # LIN: 20 kbit/s at most
        return "LIN"
    if seen_break and abs(rate - 250000) < 7500:
        return "DMX512"
    if not seen_break and abs(rate - 31250) < 950:
        return "MIDI"
    return None


def describe(report):
    """A detection() report in words. The confidence flag comes first."""
    confidence, protocol = report["confidence"], report["protocol"]
    if confidence is None:
        return "Nothing identified."
    lines = [{"known": "KNOWN protocol (a stored signature matched, and the latest frames were all right): ",
              "matched": "PROBABLY (a stored signature matched, but not enough good frames in a row yet): ",
              "inferred": "GUESS (no signature matched, set up from the timing alone): ",
              "named": "RECOGNIZED but this chip cannot receive it: "}[confidence] + str(protocol)]
    if report["kind"]:
        lines.append("Its speed%s would fit %s." % (" and its breaks" if report["break"] else "", report["kind"]))
    if report["bit_rate"]:
        lines.append("about %d bit/s%s" % (report["bit_rate"],
                                           ", %d bits per frame" % report["frame_bits"] if report["frame_bits"] else ""))
    if report["parity"]:
        lines.append(report["parity"] + " parity")
    if report["loaded"]:
        lines.append("Received bytes come out of P5 (115200 8N1).")
    if report["lost_bytes"]:
        lines.append("Some bytes were lost: the source is faster than the output.")
    return "\n".join(lines)


class SPITransport:
    """A transport over machine.SPI or machine.SoftSPI (mode 0, MSB first) and a chip-select machine.Pin.

    The chip samples the SPI pins with its own clock: keep the baud rate well below chip clock / 4.
    """

    def __init__(self, spi, cs):
        self.spi = spi
        self.cs = cs
        cs.value(1)

    def transfer(self, data):
        received = bytearray(len(data))
        self.cs.value(0)
        try:
            self.spi.write_readinto(bytes(data), received)
        finally:
            self.cs.value(1)
        return bytes(received)


class Chip:
    def __init__(self, transport):
        self.transport = transport

    def write(self, addr, value):
        self.transport.transfer(bytes((0x80 | addr, value & 0xFF)))

    def read(self, addr):
        return self.transport.transfer(bytes((addr, 0)))[1]

    def check_id(self):
        """Raise OSError unless the chip answers. Call this first: it catches wiring and reset problems."""
        value = self.read(ID)
        if value != CHIP_ID:
            raise OSError("no protocol emulator: ID reads 0x%02x, expected 0x%02x" % (value, CHIP_ID))

    # ---- protocol detection ----

    def start_detection(self):
        """Listen on P11 and P12 and work out what is there. It uses both engines: do not load them until you stop.

        Raises OSError on a chip without the detector.
        """
        self.write(AUTO, 1)
        if not self.read(AUTO) & AUTO_ON:
            raise OSError("this chip has no protocol detector")

    def stop_detection(self):
        self.write(AUTO, 0)

    def detection(self, clock_hz=60000000):
        """What the detector says now, as a dict. `confidence` is the flag to look at:

            "known"     a stored signature matched, and by the rules of that protocol the latest frames were all right
            "matched"   a stored signature matched and its receiver is running, but there were not enough good frames in a
                        row yet, or the latest one was wrong
            "inferred"  no signature matched: a generic receiver was set up from the timing. Treat it as a guess
            "named"     a signature matched, but the chip cannot receive it (it keeps listening)
            None        nothing identified yet

        `kind` is a hint for a UART whose speed and breaks fit MIDI, LIN or DMX512, else None.
        """
        # while the detector loads an engine (about 12 us) reads return other registers: read until two passes agree
        previous = None
        for _ in range(10):
            values = tuple(self.read(addr) for addr in range(AUTO, AUTO_FRAME + 1))
            if values == previous:
                break
            previous = values
        else:
            raise OSError("the detector's report does not hold still")
        flags, entry, features_lo, features_hi, unit_0, unit_1, unit_2, frame = values
        features = features_lo | features_hi << 8
        loaded, matched = bool(flags & AUTO_LOADED), bool(flags & AUTO_MATCHED)
        confidence = ("known" if flags & AUTO_KNOWN else "matched" if matched else "inferred") if loaded else \
            "named" if matched else None
        protocol = None
        if matched and entry < len(SIGNATURE_NAMES):
            protocol = SIGNATURE_NAMES[entry]
        elif loaded:
            protocol = "clocked" if features & 1 else "asynchronous"
        other = CLOCKED_NAMES if features & 1 else UNCLOCKED_NAMES
        report = {"on": bool(flags & AUTO_ON), "loaded": loaded, "confidence": confidence, "protocol": protocol,
                  "lost_bytes": bool(flags & AUTO_LOST), "transmit_allowed": bool(flags & AUTO_TX_ALLOWED),
                  "features": [other.get(bit, name) for bit, name in enumerate(FEATURE_NAMES) if features >> bit & 1],
                  "break": bool(flags & AUTO_BREAK), "kind": None,
                  "bit_clocks": None, "bit_rate": None, "frame_bits": None, "parity": None}
        unit = unit_0 | unit_1 << 8 | (unit_2 & 15) << 16
        if confidence and not features & 1 and 0 < unit < 0xFFFFF:      # a bit time only means something with no clock
            report.update(bit_clocks=unit, bit_rate=int(clock_hz / unit + 0.5), frame_bits=frame or None)
            if protocol == "UART" and frame == 10:
                report["kind"] = uart_kind(unit, report["break"], clock_hz)
            if matched and frame == 11:
                report["parity"] = "odd" if flags & AUTO_ODD else "even"
        return report

    def detect(self, timeout_ms=30000, clock_hz=60000000):
        """Start detecting and wait until the protocol is known, or a receiver runs for one that no signature matches.
        Returns detection(); on a timeout it says what there is.

        The detector stays on: received bytes come out of P5 as a UART, 115200 8N1. Call stop_detection() when done.
        """
        self.start_detection()
        start = _ticks_ms()
        while True:
            report = self.detection(clock_hz)
            if report["confidence"] in ("known", "inferred") or _ticks_diff(_ticks_ms(), start) >= timeout_ms:
                return report

    def engine(self, number):
        if not 0 <= number < ENGINES:
            raise ValueError("there is no engine %d" % number)
        return Engine(self, number)


class Engine:
    """One engine. Every method selects the engine first, so two Engine objects can be used in turn.

    Not safe to call from an interrupt handler or a second core while another call is running.
    """

    def __init__(self, chip, number):
        self.chip = chip
        self.number = number
        self.settings = reset_settings(number)

    def _select(self):
        self.chip.write(SEL, self.number)

    def _flags(self):
        ctrl = 0
        for name, bit in CTRL_FLAGS:
            if self.settings[name]:
                ctrl |= bit
        return ctrl

    # ---- setting up ----

    def load(self, image):
        """Stop the engine, upload the table and every setting, and empty both FIFOs. Then call start()."""
        settings = reset_settings(self.number)
        for name, value in image["settings"].items():
            if name not in settings:
                raise ValueError("unknown setting " + name)
            settings[name] = value
        self.settings = settings
        self.stop()                                    # the chip ignores table writes while the engine is enabled
        self.load_table(image["table"])
        self.configure()
        self.clear()

    def load_table(self, table):
        """Write table words (7 bytes each, low byte first). The engine must be stopped."""
        self._select()
        write = self.chip.write
        for state, word in enumerate(table):
            write(TBL_STATE, state)
            for i in range(6):
                write(TBL_B0 + i, word[i])
            write(TBL_B6, word[6])
            write(TBL_COMMIT, 0)

    def configure(self):
        """Write self.settings to the registers. (The mode flags go into CTRL with start() and stop().)"""
        self._select()
        s = self.settings
        write = self.chip.write
        for addr, name in ((PIN_LINE, "pin_line"), (PIN_SCK, "pin_sck"), (PIN_CS, "pin_cs"),
                           (PIN_IN, "pin_in"), (PIN_IN2, "pin_in2"), (PIN_SELECT, "pin_select"), (IRQ_LEVEL, "irq_level"),
                           (PULSE_LONG, "pulse_long"), (PULSE_TIMEOUT, "pulse_timeout"),
                           (MATCH, "match"), (MASK, "mask"),
                           (CRC_WIDTH, "crc_width"), (CRC_INVERT, "crc_invert")):
            write(addr, s[name])
        period = int(s["period"])                      # 7.5: ticks of 7 and 8 clocks in turn
        write(MODE, s["pulse_rx"] | (s["period"] != period) << 1)
        write(PER_LO, period & 0xFF)
        write(PER_LO + 1, period >> 8)
        for addr, name in ((CRC_POLY, "crc_poly"),
                           (CRC_INIT, "crc_init"), (CRC_RESIDUE, "crc_residue")):
            write(addr, s[name] & 0xFF)
            write(addr + 1, s[name] >> 8)
        write(STUFF, (s["stuff_only_ones"] << 4) | s["stuff_limit"])

    def start(self):
        self._select()
        self.chip.write(CTRL, self._flags() | CTRL_ENABLE)

    def stop(self):
        """Disable the engine: it goes back to state 0 and releases its pins. The FIFOs keep their bytes."""
        self._select()
        self.chip.write(CTRL, self._flags())

    def clear(self):
        """Empty both FIFOs and forget a receive overflow."""
        self._select()
        self.chip.write(FIFO_CLEAR, 0)

    # ---- bytes ----

    def send(self, data, timeout_ms=1000):
        """Queue bytes for transmission, waiting while the transmit queue is full.

        The queue holds 2048 bytes in engine 0 and 8 in engine 1: more than that does not fit before start(). Raises OSError on timeout; earlier bytes of `data` stay queued.
        """
        self._select()
        for count, byte in enumerate(data):
            if not self._wait_until_clear(TX_FULL, timeout_ms):
                raise OSError("send timed out after %d of %d bytes (is the engine started?)" % (count, len(data)))
            self.chip.write(TX, byte)

    def read(self, count, timeout_ms=1000):
        """Return `count` received bytes, or fewer if no new byte arrives for `timeout_ms`.

        The receive FIFO holds 16 bytes and the chip drops what does not fit: read while a long frame arrives,
        and check status()["rx_overflow"].
        """
        self._select()
        received = bytearray()
        while len(received) < count and self._wait_until_clear(RX_EMPTY, timeout_ms):
            received.append(self.chip.read(RX))
        return bytes(received)

    def read_available(self):
        """Return the bytes waiting now, without waiting (at most one FIFO's worth)."""
        self._select()
        received = bytearray()
        while len(received) < 16 and not self.chip.read(FIFO_STATUS) & RX_EMPTY:
            received.append(self.chip.read(RX))
        return bytes(received)

    def _wait_until_clear(self, flag, timeout_ms):
        start = _ticks_ms()
        while self.chip.read(FIFO_STATUS) & flag:
            if _ticks_diff(_ticks_ms(), start) >= timeout_ms:
                return False
        return True

    # ---- status ----

    def status(self):
        self._select()
        busy = self.chip.read(STATUS)
        ctrl = self.chip.read(CTRL)
        fifo = self.chip.read(FIFO_STATUS)
        return {
            "enabled": bool(ctrl & CTRL_ENABLE),
            "busy": bool(busy & (1 << self.number)),       # the program is not in state 0
            "tx_empty": bool(fifo & TX_EMPTY),
            "tx_full": bool(fifo & TX_FULL),
            "rx_empty": bool(fifo & RX_EMPTY),
            "rx_full": bool(fifo & RX_FULL),
            "rx_overflow": bool(fifo & RX_OVERFLOW),       # a received byte was lost; clear() resets it
        }
