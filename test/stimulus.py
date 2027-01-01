# Constrained-random stimulus for the whole chip: a list of (rst_n, ui_in, uio_in), one per clock, from a seed.
#
# A session is host traffic over the real SPI pins (random SPI speed): random settings for both engines, random or
# shipped program tables, then a mix of register reads and writes, FIFO traffic, table writes to running engines,
# reloads and resets, while the protocol pins move at random. The stimulus does not react to the chip, so it can be
# generated up front and replayed by any simulator.
#
# Constraints (the documented domain): SPI half period of at least 3 clocks, CRC width 1..16.

import itertools
import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "compiler"))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "sw", "model"))
import can_frame  # noqa: E402
import smc  # noqa: E402

from chip_model import AB, AW, NS, W, REGISTERS  # noqa: E402

PROGRAMS = os.path.join(os.path.dirname(__file__), "..", "programs")


# Extra sessions of servo_rx, with seeds of their own: the pulse timer shows on the pins only through the few programs that
# measure pulses, and not in every session. (A program's usual seed is its place in the list, so it moves when a program is
# added; these stay.)
PULSE_SESSIONS = [(f"pulse{seed}", seed, "servo_rx") for seed in (801, 803, 805)]


def shipped_programs():
    return sorted(f[:-3] for f in os.listdir(PROGRAMS) if f.endswith(".sm"))


def compile_program(name):
    order, states = smc.parse(open(os.path.join(PROGRAMS, name + ".sm"), encoding="utf-8").read())
    assert not smc.check(order, states)
    return smc.encode(order, states, AB)[1]


def random_word(rng, k):
    """A table word for a program of k states: arcs stay inside the program, short dwells, every code possible."""
    word = 0
    # conditions are 5 bits: the low 4 in the arc, bit 4 of arcs 0 and 1 in the default arc's condition field (whose
    # other two bits are unused and get random values, to show they are ignored)
    hi = 0
    for i in range(2):
        cond = rng.choice([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12] * 3 + [13, 14, 15, 16, 17, 18] + [rng.randrange(19, 32)])
        word |= ((cond & 15) << AB | rng.randrange(k)) << (i * AW)
        hi |= (cond >> 4) << i
    word |= ((rng.randrange(4) << 2 | hi) << AB | rng.randrange(k)) << (2 * AW)
    ctr = rng.randrange(4)
    pins = 0
    for i in range(3):
        pins |= rng.choice([0, 0, 0, 1, 2, 2, 1, 3]) << (2 * i)
    op = rng.choice([0, 0, 0] + list(range(16)))
    dwell = rng.choice([0, 0, 0, 0, 1, 1, 2, 3, 5, 7] + [rng.randrange(32)])
    c1 = rng.choice([0, 0, 0, 1, 2, 3, 4, 5, 6, 7])
    for value, lo in ((ctr, 0), (pins, 2), (op, 8), (dwell, 12), (rng.randrange(16), 17), (c1, 21)):
        word |= value << (3 * AW + lo)
    assert word < 1 << W
    return word


class Stimulus:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.cycles = []
        self.rst = 0
        self.sck, self.csn, self.mosi = 0, 1, 0
        self.pins = self.rng.getrandbits(13)          # P0..P4 and uio[0..7]
        self.bus = None                               # traffic for uio[0] and uio[1]: one (a, b) per clock
        self.activity = 0.05                          # chance per clock that a protocol pin changes
        self.enabled = [0, 0]
        self.ctrl = [0, 0]
        self.sel = 0

    # ---- pins ----
    def idle(self, n):
        for _ in range(n):
            if self.rng.random() < self.activity:
                for _ in range(self.rng.choice([1, 1, 1, 2, 4])):
                    self.pins ^= 1 << self.rng.randrange(13)
            if self.bus:
                a, b = next(self.bus)
                self.pins = self.pins & ~(3 << 5) | a << 5 | b << 6
            ui = self.sck | self.csn << 1 | self.mosi << 2 | (self.pins & 31) << 3
            self.cycles.append((self.rst, ui, self.pins >> 5))

    def reset(self, n=4):
        self.rst, self.csn, self.sck = 0, 1, 0
        self.idle(n)
        self.rst = 1
        self.enabled, self.ctrl, self.sel = [0, 0], [0, 0], 0
        self.idle(4)

    # ---- host SPI ----
    def transfer(self, data, half=None, clocks=None):
        """Send bytes (or only the first `clocks` SCK pulses: an aborted access) in one chip-select."""
        half = half or self.half
        self.csn = 0
        self.idle(half)
        bits = [(b >> i) & 1 for b in data for i in range(7, -1, -1)]
        for bit in bits[:clocks]:
            self.mosi = bit
            self.idle(half)
            self.sck = 1
            self.idle(half)
            self.sck = 0
        self.idle(half)
        self.csn = 1
        self.idle(half)

    def write(self, addr, value):
        self.transfer([0x80 | addr, value & 0xFF])

    def read(self, addr):
        self.transfer([addr, self.rng.getrandbits(8)])

    def select(self, sel):
        self.sel = sel
        self.write(0x02, sel)

    def control(self, value):
        self.write(0x03, value)
        if self.sel < 2:
            self.enabled[self.sel], self.ctrl[self.sel] = value & 1, value

    def commit(self, state, word):
        self.write(0x06, state)
        for b in range(6):
            self.write(0x07 + b, word >> (8 * b))
        self.write(0x16, word >> 48)
        self.write(0x0D, self.rng.getrandbits(8))

    # ---- parts of a session ----
    def random_pin_number(self, kind):
        r = self.rng.random()
        if kind == "out":
            return self.rng.randrange(5, 19) if r < 0.85 else self.rng.choice([31, 0, 3, 19, 25])
        return self.rng.randrange(0, 19) if r < 0.9 else self.rng.choice([31, 19, 25])

    def configure(self, engine):
        rng = self.rng
        self.select(engine)
        self.write(0x04, rng.choice([0, 1, 1, 1, 2, 2, 3, 5]))
        self.write(0x05, 0 if rng.random() < 0.97 else 1)
        shared = rng.random() < 0.3                     # both engines on the same pins now and then
        for addr in (0x0E, 0x0F, 0x10):
            self.write(addr, 11 + addr - 0x0E if shared else self.random_pin_number("out"))
        for addr in (0x11, 0x17):
            self.write(addr, self.random_pin_number("in"))
        self.write(0x27, self.random_pin_number("in") if rng.random() < 0.25 else 31)      # select pin
        if rng.random() < 0.6:
            self.write(0x18, rng.choice([1, 5, 8, 15, 16, rng.randrange(1, 17)]))
            for addr in (0x19, 0x1A, 0x1B, 0x1C, 0x1D, 0x1E):
                self.write(addr, rng.choice([0, 0, rng.getrandbits(8)]))
            self.write(0x1F, rng.getrandbits(8))
        if rng.random() < 0.6:
            self.write(0x20, rng.choice([1, 2, 3, 5, 6, 0x15, 0x16, 0x12]))
        if rng.random() < 0.6:                          # pulse timer: thresholds the random pin changes can cross
            self.write(0x22, rng.choice([0, 1, 2, 4, 8, 20]))
            self.write(0x23, rng.choice([1, 3, 8, 20, 60]))
            self.write(0x24, rng.getrandbits(8))
        if rng.random() < 0.5:                          # rx_match: often an easy byte, often a mask with holes
            self.write(0x25, rng.choice([0x00, 0xFF, rng.getrandbits(8)]))
            self.write(0x26, rng.choice([0xFF, 0xFE, 0x00, rng.getrandbits(8)]))
        if rng.random() < 0.5:
            self.write(0x21, rng.choice([0, 1, 2, 4, 8, 15]))

    def load(self, engine, words):
        self.select(engine)
        for state, word in enumerate(words):
            self.commit(state, word)

    def fill_tx(self, n):
        for _ in range(n):
            self.write(0x12, self.rng.getrandbits(8))

    def host_action(self):
        rng = self.rng
        kind = rng.choices(
            ["read", "write", "tx", "rx", "status", "burst", "sel", "ctrl", "commit", "clear", "abort", "wait",
             "reset", "reload"],
            [14, 8, 14, 14, 8, 3, 8, 5, 2, 2, 1, 16, 0.4, 0.6])[0]
        if kind == "read":
            self.read(rng.choice(list(REGISTERS) + [rng.randrange(128)]))
        elif kind == "write":
            addr = rng.choice([a for a in REGISTERS if a not in (0x02, 0x03, 0x0D, 0x15)] + [rng.randrange(0x25, 128)])
            if addr == 0x18:
                self.write(addr, rng.randrange(1, 17))
            else:
                self.write(addr, rng.getrandbits(8))
        elif kind == "tx":
            self.write(0x12, rng.getrandbits(8))
        elif kind == "rx":
            self.read(0x13)
        elif kind == "status":
            self.read(rng.choice([0x01, 0x14, 0x14]))
        elif kind == "burst":
            self.fill_tx(rng.randrange(6, 12))
            self.read(0x14)
        elif kind == "sel":
            self.select(rng.choice([0, 0, 0, 1, 1, 1, 2, 255]))
        elif kind == "ctrl":
            self.control(rng.getrandbits(5) | (rng.random() < 0.8))
        elif kind == "commit":                            # a table write to an engine that may be running
            self.commit(rng.randrange(NS), random_word(rng, NS))
        elif kind == "clear":
            self.write(0x15, 0)
        elif kind == "abort":
            self.transfer([rng.getrandbits(8), rng.getrandbits(8), rng.getrandbits(8)], clocks=rng.randrange(1, 24))
        elif kind == "wait":
            self.activity = rng.choice([0.01, 0.05, 0.05, 0.2, 0.6])
            self.idle(rng.randrange(20, 600))
        elif kind == "reset":
            self.reset(rng.randrange(1, 6))
        elif kind == "reload":
            e = rng.randrange(2)
            self.select(e)
            self.control(0)
            for _ in range(rng.randrange(1, 4)):
                self.commit(rng.randrange(NS), random_word(rng, NS))
            self.control(rng.getrandbits(5) | 1)


def edge_words():
    """Toggle the output for every input edge the program sees."""
    text = """
      state LOW  { dwell 0; pins line=0; on edge -> HIGH; else -> LOW }
      state HIGH { dwell 0; pins line=1; on edge -> LOW;  else -> HIGH }
    """
    order, states = smc.parse(text)
    return smc.encode(order, states, AB)[1]


def drain_words():
    """Send the first two bits of every queued byte on the line, a clock each: a byte leaves the queue every 4 clocks."""
    text = """
      state IDLE { dwell 0; on tx_nonempty -> TAKE; else -> IDLE }
      state TAKE { dwell 0; pull; c0 = 2; else -> SEND }
      state SEND { dwell 0; shift_out; c0--; on c0_zero -> IDLE; else -> SEND }
    """
    order, states = smc.parse(text)
    return smc.encode(order, states, AB)[1]


def repeat_words(pause):
    """Messages of six bytes, each sent 3 times: `keep` marks the first byte, `rewind` goes back to it. `pause`: ticks from
    the rewind to the next pull; with a short one the front queue is still being filled again."""
    text = """
      state IDLE { dwell 0; on tx_nonempty -> KEEP; else -> IDLE }
      state KEEP { dwell 0; pull; keep; c0 = 5; else -> SEND }
      state SEND { dwell 0; shift_out; else -> TAKE }
      state TAKE { dwell 1; pull; c0--; on c0_zero -> LAST; else -> SEND }
      state LAST { dwell 0; shift_out; c1--; on c1_zero -> DONE; else -> BACK }
      state BACK { dwell %d; rewind; else -> AGAIN }
      state AGAIN { dwell 0; pull; c0 = 5; else -> SEND }
      state DONE { dwell 0; c1 = 3; else -> IDLE }
    """ % pause
    order, states = smc.parse(text)
    return smc.encode(order, states, AB)[1]


def noise(rng):
    """A second wire nobody uses: irregular pulses, so that it is not taken for a clock."""
    level = 1
    while True:
        level ^= 1
        for _ in range(rng.choice([17, 40, 90, 230]) + rng.randrange(30)):
            yield level


def traffic(kind, rng):
    """What the protocol detector listens to: (P11, P12), one pair per clock, for ever."""
    def hold(n, a, b):
        for _ in range(n):
            yield a, b

    half = rng.choice([8, 10, 13, 20])
    if kind == "spi":                                       # data on one wire, clock on the other, any mode
        idle, swap, late = rng.randrange(2), rng.randrange(2), rng.randrange(2)
        a = 1
        while True:
            for _ in range(rng.randrange(1, 4) * 8):
                new = rng.randrange(2)
                for level, data in ((idle, a if late else new), (1 - idle, new)):
                    for x, y in hold(half, data, level):
                        yield (y, x) if swap else (x, y)
                a = new
            for x, y in hold(half * rng.choice([6, 12]), a, idle):
                yield (y, x) if swap else (x, y)
    elif kind in ("i2c", "i2cread"):                        # SDA on P11, SCL on P12
        while True:
            yield from hold(half * 12, 1, 1)
            yield from hold(half, 0, 1)                     # START
            sda = 0
            length, first = rng.randrange(1, 4) * 9, rng.randrange(1, 3) * 9 if kind == "i2cread" else 0
            for i in range(length + first):
                if first and i == first:                    # a repeated START
                    yield from hold(half // 2, sda, 0)
                    yield from hold(half - half // 2, 1, 0)
                    yield from hold(half // 2, 1, 1)
                    yield from hold(half - half // 2, 0, 1)
                    sda = 0
                yield from hold(half // 2, sda, 0)
                sda = rng.randrange(2)
                yield from hold(half - half // 2, sda, 0)
                yield from hold(half, sda, 1)
            yield from hold(half // 2, sda, 0)
            yield from hold(half - half // 2, 0, 0)
            yield from hold(half, 0, 1)                     # STOP
    elif kind == "ps2":                                     # data on P11, clock on P12: 11 clocks, data changes while high
        while True:
            for bit in [0] + [rng.randrange(2) for _ in range(9)] + [1]:
                yield from hold(half // 2, bit, 1)
                yield from hold(half, bit, 0)
                yield from hold(half - half // 2, bit, 1)
            yield from hold(half * rng.choice([12, 30]), 1, 1)
    elif kind == "ws2812":
        while True:
            for _ in range(24 * rng.randint(1, 4)):
                high = rng.choice([21, 48])
                yield from hold(high, 1, 0)
                yield from hold(75 - high, 0, 0)
            yield from hold(3000, 0, 0)
    elif kind == "usb":                                     # low-speed packets: both wires low for two bits at the end
        while True:
            level = 1
            for bit in [0] * 7 + [1] + [rng.randrange(2) for _ in range(24)]:
                level ^= not bit
                yield 1 - level, 1 - level                  # one wire changes a clock before the other
                yield from hold(39, 1 - level, level)
            yield from hold(80, 0, 0)
            yield from hold(40 * rng.choice([4, 30]), 0, 1)
    elif kind == "manchester":
        while True:
            for bit in [1] + [rng.randrange(2) for _ in range(16)]:
                yield from hold(50, 1 - bit, 1)
                yield from hold(50, bit, 1)
            yield from hold(50 * rng.choice([6, 20]), 1, 1)
    else:                                                   # one asynchronous wire, the other one noise
        other = noise(rng)
        bit = {"can": 120, "can1m": 60, "uart1m": 60}.get(kind, 64)       # 60: 4 ticks per bit
        sent = 0
        for clock in itertools.count():
            if kind == "turncoat" and clock == 100:         # a good UART, and then something else on the same wire
                kind = "junk"
            if kind == "uart30":
                # 30 good frames, silence, and a pulse off the bit grid, over and over. The last frame would only count when
                # another one starts, but the end of the pulse's own counts: in the silence the count is 30, one short
                sent += 1
                if sent % 31 == 0:
                    for n, level in ((40 * bit, 1), (bit * 3 // 2, 0), (20 * bit, 1)):
                        for _ in range(n):
                            yield level, next(other)
            if kind == "break":                             # LIN, DMX512: held low for longer than a frame, now and then
                sent += 1                                   # ... and rarely a bit too short for a break: a bad frame
                if sent % 24 == 0:
                    low = 11 if sent > 200 and rng.random() < 0.3 else rng.choice([13, 14, 20, 40])
                    for n, level in ((low * bit, 0), (rng.choice([1, 2, 5]) * bit, 1)):
                        for _ in range(n):
                            yield level, next(other)
            if kind in ("uart", "uart7", "uart1m", "uart30", "uartpar", "turncoat", "break"):
                data = 7 if kind == "uart7" else 8
                word = rng.getrandbits(data)
                parity = [(word.bit_count() + 1) & 1] if kind == "uartpar" else []          # odd
                levels = [0] + [word >> i & 1 for i in range(data)] + parity + [1] * rng.choice([1, 1, 2, 3, 14])
            elif kind.startswith("can"):
                levels = can_frame.frame(rng.getrandbits(11), [rng.getrandbits(8) for _ in range(rng.randrange(3))])[1]
                levels = levels + [1, 0] + [1] * rng.choice([11, 14, 25])
            else:                                           # "junk": pulses of no particular length
                levels = [rng.randrange(2)]
                bit = rng.randrange(5, 200)
            for level in levels:
                for _ in range(bit):
                    yield level, next(other)


# (what is on the bus, seed, clocks) of the detector sessions of the random tests
DETECTOR_SESSIONS = [("spi", 800, 80000), ("i2c", 811, 80000), ("uart", 812, 100000), ("can", 803, 200000),
                     ("uart7", 804, 100000), ("uart1m", 805, 80000), ("junk", 806, 60000),
                     ("uartpar", 807, 100000), ("can1m", 808, 120000), ("i2cread", 809, 100000), ("turncoat", 810, 260000),
                     ("uart30", 812, 200000), ("ps2", 813, 60000), ("ws2812", 814, 80000), ("usb", 815, 80000),
                     ("manchester", 816, 80000), ("break", 817, 260000)]


def puller_words():
    """Pull the line and let go of it, over and over."""
    text = """
      state REL  { dwell 31; pins line=1; else -> PULL }
      state PULL { dwell 31; pins line=0; else -> REL }
    """
    order, states = smc.parse(text)
    return smc.encode(order, states, AB)[1]


def detector_session(s, kind, cycles):
    """The protocol detector: started by P4 or by the host, fed `kind` traffic, then asked to let an engine pull."""
    rng = s.rng
    s.activity = 0.0
    s.bus = traffic(kind, rng)
    pin_start = rng.random() < 0.8
    s.pins = s.pins & ~0b11100 | pin_start << 4 | (rng.random() < 0.3) << 3          # P4 start, P3 calibrate, P2 low
    s.reset()
    if not pin_start:
        s.write(0x28, 1)
    start = len(s.cycles)
    raised = armed = taken = False
    while len(s.cycles) < start + cycles:
        done = len(s.cycles) - start
        if not taken and done > cycles * 0.5:
            taken = True                                    # a table write (refused: the engine runs) is enough to
            s.select(1)                                     # take over: both engines go on, but no byte may move
            s.write(0x0D, 0)
            s.write(0x15, 0)                                # and empty the report queue: it must stay empty
            s.idle(6000)
            s.select(0)
        if armed and rng.random() < 0.15:                   # release P2 for a moment, perhaps while a pad is pulled
            s.pins &= ~(1 << 2)
            s.idle(rng.randrange(3, 40))
            s.pins |= 1 << 2
        if not raised and done > cycles * 0.6:
            raised = True
            s.pins |= 1 << 2                                # P2: transmit enable, while no engine pulls yet
        if not armed and done > cycles * 0.75:
            armed = True
            for engine, pad in enumerate(rng.choice([(11, 12), (12, 11)])):       # one engine on each pad
                s.select(engine)
                s.control(0)
                s.load(engine, puller_words())
                s.write(0x04, rng.choice([40, 60]))         # slow: the bus is quiet long enough in between
                s.write(0x05, 0)
                s.write(0x0E, pad)
                s.control(1 | 8)                            # open drain
        if kind == "uart30":                                # nothing else: is the gate still shut?
            s.read(0x28)
            s.idle(200)
            continue
        action = rng.random()
        if action < 0.25:
            s.read(rng.randrange(0x28, 0x30))
        elif action < 0.27:
            s.read(rng.choice([0x01, 0x14]))
        elif action < 0.275:
            s.pins ^= 1 << 2
        elif action < 0.278:
            s.write(0x28, rng.choice([1, 1, 0]))
        elif action < 0.28:
            s.reset(rng.randrange(1, 6))
        else:
            s.idle(rng.randrange(100, 900))
    s.write(0x28, 0)                                        # stop it, and start it again
    s.read(0x28)
    s.write(0x28, 1)
    s.idle(200)
    return s.cycles


def stream_words():
    """A loopback program: take a byte from the transmit FIFO when there is one, hand it straight back to the host."""
    text = """
      state IDLE { dwell 0; on tx_nonempty -> TAKE; else -> IDLE }
      state TAKE { dwell 0; pull; else -> GIVE }
      state GIVE { dwell 3; push; else -> IDLE }
    """
    order, states = smc.parse(text)
    return smc.encode(order, states, AB)[1]


def session(seed, cycles=30000, program=None):
    """One random session: set up both engines, then `cycles` clocks of traffic. `program`: a shipped program name,
    "stream" (bytes flow through both FIFOs, with the host sometimes too slow), "extremes" (what random traffic does
    not reach: every table bit set and cleared, a tick period above 32768), or None for random tables."""
    s = Stimulus(seed)
    rng = s.rng
    s.half = rng.choice([3, 3, 3, 4, 5, 8])
    if program and program.startswith("detect-"):
        return detector_session(s, program[len("detect-"):], cycles)
    s.reset()
    if program == "extremes":
        for engine in (0, 1):
            s.load(engine, [(1 << W) - 1] * NS)
            s.load(engine, [0] * NS)
        for engine in (0, 1):                           # every bit of the stuffing rule set and cleared
            s.select(engine)
            for value in (0x1F, 0x00, 0x1F):
                s.write(0x20, value)
        s.select(0)
        s.write(0x05, 0x81)                             # period 0x8101
        s.control(1)
        s.idle(2 * 0x8101 + 100)
        return s.cycles
    if program == "edges":                              # a tick every clock, a busy input, and a program that waits
        s.select(0)                                     # for edges: an edge in the clock a state is entered counts
        s.load(0, edge_words())
        s.write(0x11, 0)
        s.write(0x0E, 11)
        s.control(1)
        s.activity = 0.5
        s.idle(cycles)
        return s.cycles
    if program == "long queue":                         # engine 0 with far more bytes waiting than its first 8, drained
        s.activity, s.pins = 0, 0                       # quiet inputs: the detector must not start and take the engine
        s.select(0)                                     # as fast as an engine can while the host adds more
        s.write(0x0E, 13)
        while len(s.cycles) < cycles:
            s.control(0)
            s.load(0, drain_words() if rng.random() < 0.5 else repeat_words(rng.choice([0, 1, 2, 5])))
            if rng.random() < 0.3:
                s.write(0x15, 0)                        # empty the queue, now and then with bytes still in it
            s.write(0x04, rng.choice([1, 24]))              # a byte leaves every 4 clocks, or about as fast as they come
            s.fill_tx(rng.choice([3, 8, 9, 10, 40, 90]))
            s.control(1)
            s.idle(rng.randrange(400))
            s.fill_tx(rng.randrange(30))
            s.read(0x14)
        return s.cycles
    for engine in (0, 1):
        s.configure(engine)
        if program == "stream":
            s.load(engine, stream_words())
        elif program:
            s.load(engine, compile_program(program))
        else:
            k = rng.choice([2, 3, 4, 4, 6, 6, 8, 8, 12, 32])
            s.load(engine, [random_word(rng, k) for _ in range(k)])
        s.fill_tx(rng.randrange(0, 9))
        flags = rng.getrandbits(4) << 1
        s.control(flags | 1)
    end = len(s.cycles) + cycles
    while len(s.cycles) < end:
        if program == "stream" and rng.random() < 0.9:
            s.select(rng.randrange(2))
            for _ in range(rng.randrange(1, 14)):           # more than a FIFO holds, now and then
                s.write(0x12, rng.getrandbits(8))
            s.read(0x14)
            for _ in range(rng.choice([0, 1, 3, 8, 12])):
                s.read(0x13)
            s.read(0x14)
        else:
            s.host_action()
    return s.cycles
