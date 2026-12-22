# Constrained-random stimulus for the whole chip: a list of (rst_n, ui_in, uio_in), one per clock, from a seed.
#
# A session is host traffic over the real SPI pins (random SPI speed): random settings for both engines, random or
# shipped program tables, then a mix of register reads and writes, FIFO traffic, table writes to running engines,
# reloads and resets, while the protocol pins move at random. The stimulus does not react to the chip, so it can be
# generated up front and replayed by any simulator.
#
# Constraints (the documented domain): SPI half period of at least 3 clocks, CRC width 1..16.

import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "compiler"))
import smc  # noqa: E402

from chip_model import AB, AW, NS, W, REGISTERS  # noqa: E402

PROGRAMS = os.path.join(os.path.dirname(__file__), "..", "programs")


def shipped_programs():
    return sorted(f[:-3] for f in os.listdir(PROGRAMS) if f.endswith(".sm"))


def compile_program(name):
    order, states = smc.parse(open(os.path.join(PROGRAMS, name + ".sm"), encoding="utf-8").read())
    assert not smc.check(order, states)
    return smc.encode(order, states, AB)[1]


def random_word(rng, k):
    """A table word for a program of k states: arcs stay inside the program, short dwells, every code possible."""
    word = 0
    for i in range(3):
        cond = rng.choice([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12] * 3 + [13, 14, 15])
        word |= (cond << AB | rng.randrange(k)) << (i * AW)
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
            ui = self.sck | self.csn << 1 | self.mosi << 2 | (self.pins & 15) << 3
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
            addr = rng.choice([a for a in REGISTERS if a not in (0x02, 0x03, 0x0D, 0x15)] + [rng.choice([a for a in range(0x25, 128) if not 0x28 <= a <= 0x2F])])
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
