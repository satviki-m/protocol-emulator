"""Cycle-level reference model of the on-chip protocol detector (docs/autodetect.md). The RTL is to be checked against it.

Every variable of `Detector` stands for a hardware register: counters and timers that saturate, flags, and comparisons
with constants. There is no edge buffer, no division and no multiplication by a variable (the few `*` and `//` by
constants are shifts and adds). `segment(a, b, n)` means "the two pins hold these levels for n clocks"; `step(a, b)` is
one clock. Inputs are assumed to have passed the two flip-flops and the glitch filter.

The detector listens, computes a 16-bit feature word, and matches it against stored signatures (mask, value). A match is a
KNOWN protocol. Without a match it tries to INFER a way to receive: a generic clocked or asynchronous program from ROM,
filled in with the measured parameters. Failing that the answer is UNKNOWN.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "compiler"))
import smc  # noqa: E402

SAT = (1 << 20) - 1            # timers are 20 bits: 17 ms at 60 MHz
LEARN_EDGES = 12               # edges of pin A used to find the unit (shortest pulse) before measuring
DECIDE_EDGES = 255             # edges on one pin (all its counter holds): enough to decide without silence
MIN_EDGES = 8                  # fewer than this and the detector keeps listening
LISTEN_PINS = (11, 12)       # P11 and P12: inputs until something is allowed to pull them low
CONFIRM_FRAMES = 31          # good frames in a row before sending is possible
MIN_HALF_PERIOD = 8          # clocks: the generic clocked receiver needs about this much per half clock period
PAUSE_UNITS = 11               # an idle pulse this long is a pause (8 data bits and parity of 0 are 10 units)
FRAME_LENGTHS = (7, 8, 9, 10, 11, 12)   # start + 5..10 bits + stop, tried side by side
FRAMES_NEEDED = 12             # good frames in a row before a frame length is believed
SLOW_FILTER_CLOCKS = 64    # every second attempt after an "unknown" one: longer spikes are ignored
FILTER_CLOCKS = 4              # the glitch filter: a new level is believed once it has lasted this long

# ---- feature bits ----
(CLOCKED, IDLE_DATA, IDLE_CLOCK, CHANGES_HIGH, CHANGES_LOW, ON_GRID, LOW_LE9, FRAME10,
 LEAD_NEC, LEAD_1WIRE, PRESENCE, CAN_RATE, UART_RATE, CAN_SHAPE, LINE_CODED, NINE_BITS) = (1 << i for i in range(16))

UART_BAUDS = (1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600, 1000000)
CAN_RATES = (125000, 250000, 500000, 1000000)


def _sig(name, ones, zeros, program):
    """A signature: the features that must be 1, those that must be 0 (all others are ignored), and the ROM program."""
    return {"name": name, "mask": ones | zeros, "value": ones, "program": program}


_SPI = CLOCKED
SIGNATURES = (                                                     # tried in order, the first match wins
    _sig("NEC infrared", LEAD_NEC, CLOCKED, None),
    _sig("1-Wire", LEAD_1WIRE | PRESENCE, CLOCKED | ON_GRID, None),
    _sig("I2C", CLOCKED | IDLE_CLOCK | CHANGES_HIGH | CHANGES_LOW | NINE_BITS, 0, "clocked_rx9"),
    _sig("SPI mode 0", _SPI | CHANGES_LOW, IDLE_CLOCK | CHANGES_HIGH | NINE_BITS, "clocked_rx"),
    _sig("SPI mode 1", _SPI | CHANGES_HIGH, IDLE_CLOCK | CHANGES_LOW | NINE_BITS, "clocked_rx"),
    _sig("SPI mode 2", _SPI | IDLE_CLOCK | CHANGES_HIGH, CHANGES_LOW | NINE_BITS, "clocked_rx"),
    _sig("SPI mode 3", _SPI | IDLE_CLOCK | CHANGES_LOW, CHANGES_HIGH | NINE_BITS, "clocked_rx"),
    _sig("CAN", IDLE_DATA | ON_GRID | CAN_RATE | CAN_SHAPE, CLOCKED | LINE_CODED, "can_frame_rx_var"),
    _sig("UART", IDLE_DATA | ON_GRID | UART_RATE | FRAME10 | LOW_LE9, CLOCKED | LINE_CODED, "uart_rx"),
)


def match(features, signatures=SIGNATURES):
    """The one block that checks every pattern: ((features ^ value) & mask) == 0, one entry per clock."""
    for signature in signatures:
        if (features ^ signature["value"]) & signature["mask"] == 0:
            return signature


def deglitch(runs, clocks):
    """The glitch filter in front of the detector, on (a, b, n) runs: per input, a level must last `clocks` clocks.

    In hardware: the synchronized input, the level believed and a small counter of how long the two have differed.
    """
    believed, pending, out = None, [0, 0], []
    for a, b, n in runs:
        levels = (a, b)
        if believed is None:
            believed = [a, b]
        while n > 0:
            waits = [clocks - pending[i] for i in (0, 1) if levels[i] != believed[i]]
            step = min([n] + [w - 1 for w in waits if w > 1]) if all(w > 1 for w in waits) else 1
            for i in (0, 1):
                if levels[i] == believed[i]:
                    pending[i] = 0
                else:
                    pending[i] += step
                    if pending[i] >= clocks:
                        believed[i], pending[i] = levels[i], 0
            if out and out[-1][:2] == believed:
                out[-1][2] += step
            else:
                out.append(believed + [step])
            n -= step
    return out


def sat(value, limit=SAT):
    return value if value < limit else limit


class Pin:
    """What is measured on each of the two pins: enough to tell whether it is a clock."""

    def __init__(self, level):
        self.level = level
        self.idle = level              # the level of the latest gap
        self.gapped = False            # a gap has been seen: bursts from here on are whole
        self.width = 0                 # clocks the present level has lasted
        self.edges = 0
        self.shortest = SAT            # shortest complete pulse
        self.irregular = [0, 0]        # low / high pulses longer than a half period, gaps included
        self.changes_high = 0          # edges seen while the OTHER pin was high / low
        self.changes_low = 0
        self.pending = False           # the latest edge is not yet counted in either
        self.burst = 0                 # edges since the last gap
        self.not8 = self.not9 = False  # some burst was not a whole number of 8 / 9 clock pulses

    def edge(self):
        if self.edges:                                     # the pulse that just ended is complete
            w = self.width
            if w < self.shortest - (self.shortest >> 2):   # a much shorter pulse: what was "regular" before was not
                self.irregular = [0, 0]
                if self.edges >= 3:
                    self.irregular[self.level] = 1
            self.shortest = min(self.shortest, w)
            if w > 2 * self.shortest - (self.shortest >> 3):   # longer than a half period, with room for jitter
                self.irregular[self.level] = sat(self.irregular[self.level] + 1, 15)
                self.idle = self.level                     # a clock stretches only where it rests
                if w >= self.shortest << 2:                # a gap: a burst of pulses has ended
                    self.end_burst()
                    self.gapped = True
        self.edges = sat(self.edges + 1, 255)
        self.burst = sat(self.burst + 1, 255)

    def count_change(self, other_level):
        """This pin's latest edge happened while the other pin was at `other_level`."""
        if other_level:
            self.changes_high = sat(self.changes_high + 1, 255)
        else:
            self.changes_low = sat(self.changes_low + 1, 255)
        self.pending = False

    def end_burst(self):
        if self.burst and self.gapped:
            self.not8 |= self.burst % 16 != 0              # edges, two per clock pulse
            self.not9 |= self.burst % 18 != 2        # I2C: START and STOP add two edges
        self.burst = 0

    def is_clock(self):
        return self.edges >= 16 and 0 in self.irregular   # one of its two levels is always a half period


class Frame:
    """One trial frame length: does every frame of `length` bit times end with the line idle?

    It has no timer. It counts the mid-bit strobes that all trials share (`mid_bits`), which restart on every edge,
    so it resynchronizes the way a UART receiver does.
    """

    def __init__(self, length):
        self.length = length
        self.running = False
        self.bits = 0                  # strobes since the start edge
        self.streak = self.best = 0    # good frames in a row, now and at most

    def strobe(self, count, level, idle):
        """`count` mid-bit strobes with the line at `level`. True / False if a frame ended here, good or not."""
        if not self.running:
            return None
        if self.bits + count < self.length:
            self.bits += count
            return None
        self.running, self.bits = False, 0                         # this strobe is the middle of the stop bit
        good = level == idle
        self.streak = sat(self.streak + 1, 15) if good else 0      # bad: wrong length, or misaligned
        self.best = max(self.best, self.streak)
        return good

    def edge(self, level, idle):
        if not self.running and level != idle:
            self.running, self.bits = True, 0


def mid_bits(since_edge, n, unit):
    """How often the middle of a bit is passed in n clocks that start `since_edge` clocks after an edge."""
    half = unit >> 1
    return (since_edge + n - half) // unit - (since_edge - half) // unit


class Detector:
    def __init__(self, clock_hz=60000000, levels=(1, 1)):
        self.clock = clock_hz
        self.pins = [Pin(levels[0]), Pin(levels[1])]
        self.done = False
        self.quiet = 0
        # long low pulses of pin A, against absolute times
        self.lead = 0
        self.release = 0             # how long the latest high pulse of pin A lasted
        self.wide_low = False        # a low between 240 and 440 us has been seen: not 1-Wire, whose lows never are
        self.short_low = False       # a low under 15 us has been seen: 1-Wire has them, a UART slow enough to mimic it not
        # asynchronous measurement of pin A
        self.unit = SAT
        self.line_idle = 1          # input A's level in its latest pause; high until one is seen
        self.restart_measurement()

    def restart_measurement(self):
        self.off_grid = 0
        self.max_low = self.max_high = 0
        self.burst_units = self.burst_run = 0
        self.can_shape = False
        self.measured = 0
        self.ones_total = self.ones = 0     # to average the unit over single-unit pulses
        self.sub = self.units = 0
        self.frames = [Frame(n) for n in FRAME_LENGTHS]

    def us(self, microseconds):
        return int(self.clock * microseconds // 1000000)

    # ---- one clock, or n clocks with unchanged pins ----

    def step(self, a, b=1):
        self.segment(a, b, 1)

    def segment(self, a, b, n):
        if self.done or n <= 0:
            return
        changed = [a != self.pins[0].level, b != self.pins[1].level]
        if changed[0]:
            self.edge_a(a)
        for i, level in enumerate((a, b)):
            if changed[i]:
                pin = self.pins[i]
                if pin.pending:
                    pin.count_change(self.pins[1 - i].level)
                pin.edge()
                pin.level, pin.width = level, 0
                pin.pending = True
        if any(changed):
            self.quiet = 0
        self.count_changes(changed)
        for pin in self.pins:
            pin.width = sat(pin.width + n)
        self.count_changes((False, False))
        self.quiet = sat(self.quiet + n)
        self.run_units(n)
        total = self.pins[0].edges + self.pins[1].edges
        if DECIDE_EDGES in (self.pins[0].edges, self.pins[1].edges) or (self.quiet == SAT and total >= MIN_EDGES):
            self.finish()

    def count_changes(self, changed):
        """Was the other pin high or low when this one changed? An edge within a quarter half period before the other
        pin's edge belongs to that edge: sender and receiver skew must not decide it."""
        for i, pin in enumerate(self.pins):
            other = self.pins[1 - i]
            if not pin.pending:
                continue
            quarter = other.shortest >> 2 if other.edges >= 3 else 0
            if changed[1 - i] or pin.width >= quarter:
                pin.count_change(other.level)

    def run_units(self, n):
        """Count the present pulse of pin A in units, and run the frame trials."""
        pin = self.pins[0]
        if self.unit == SAT:
            return
        strobes = mid_bits(self.sub, n, self.unit)
        self.sub += n
        whole = self.sub // self.unit                      # one subtraction per clock in hardware
        self.units, self.sub = sat(self.units + whole, 63), self.sub - whole * self.unit
        if strobes:
            for frame in self.frames:
                frame.strobe(strobes, pin.level, self.line_idle)

    def edge_a(self, level):
        pin = self.pins[0]
        ended, width = pin.level, pin.width
        if pin.edges:                                      # a complete pulse ended
            if ended == 0:
                self.long_lows(width)
            else:
                self.release = width
            if pin.edges <= LEARN_EDGES:
                self.unit = min(self.unit, width)
            elif width < self.unit - (self.unit >> 2):     # shorter than anything so far: start measuring again
                self.unit = width
                self.restart_measurement()
            else:
                self.measure(ended, width)
        for frame in self.frames:
            frame.edge(level, self.line_idle)
        self.sub = self.units = 0

    def measure(self, level, width):
        """The pulse that just ended, in units: `units` whole ones and `sub` clocks."""
        rounded = self.units + (self.sub + self.sub >= self.unit)
        remainder = min(self.sub, self.unit - self.sub)
        pause = rounded >= PAUSE_UNITS
        self.measured = sat(self.measured + 1, 255)
        if rounded == 1 and remainder <= self.unit >> 2:   # the shortest pulse reads low under jitter: average eight
            self.ones_total, self.ones = self.ones_total + width, self.ones + 1
            if self.ones == 8:
                self.unit, self.ones_total, self.ones = (self.ones_total + 4) >> 3, 0, 0
        if not pause and rounded <= 15 and remainder > self.unit >> 2:
            self.off_grid = sat(self.off_grid + 1, 15)
        if pause:
            if level != self.line_idle:                    # the trials so far assumed the other polarity
                self.line_idle = level
                self.frames = [Frame(n) for n in FRAME_LENGTHS]
            if self.burst_units >= 30 and self.burst_run <= 5:
                self.can_shape = True
            self.burst_units = self.burst_run = 0
            return
        self.burst_units = sat(self.burst_units + rounded, 63)
        self.burst_run = max(self.burst_run, min(rounded, 15))
        if level:
            self.max_high = max(self.max_high, min(rounded, 15))
        else:
            self.max_low = max(self.max_low, min(rounded, 15))

    def long_lows(self, width):
        """An NEC leader or a 1-Wire reset and presence pulse, wherever it falls: listening may start mid-message."""
        if width < self.us(15):
            self.short_low = True
        if self.lead & LEAD_NEC:
            return
        if self.us(240) < width < self.us(440):
            self.wide_low, self.lead = True, 0
        if self.lead & PRESENCE:
            return
        if self.lead and self.us(60) <= width <= self.us(240) and self.us(10) <= self.release <= self.us(70):
            self.lead |= PRESENCE
        elif self.us(8000) <= width <= self.us(10000):
            self.lead = LEAD_NEC
        elif self.us(440) <= width <= self.us(960) and not self.wide_low:
            self.lead = LEAD_1WIRE
        else:
            self.lead = 0

    # ---- the decision ----

    def clock_pin(self):
        """Which pin is a clock for the other one: 0, 1 or None."""
        clocks = [i for i in (0, 1) if self.pins[i].is_clock() and self.pins[1 - i].edges >= 2]
        if clocks:
            return max(clocks, key=lambda i: self.pins[i].edges)

    def rate_is(self, rates):
        """Is the unit within 3 % of one of these bit rates? (Constant comparisons.)"""
        return any(abs(self.unit * rate - self.clock) * 100 <= 3 * self.clock for rate in rates)

    def frame_length(self):
        """The length with the longest unbroken run of good frames, the shortest of them on a tie."""
        best = max(self.frames, key=lambda f: f.best)             # max() keeps the first of equals: the shortest
        reached = {f.length for f in self.frames if f.best == best.best}
        length = 11 if 11 in reached and 10 not in reached else best.length   # 8E1 (11) also passes as shorter frames
        return length if best.best >= FRAMES_NEEDED else 0

    def features(self):
        clock = self.clock_pin()
        f = self.lead if self.short_low else self.lead & ~PRESENCE
        if clock is not None:
            clk, data = self.pins[clock], self.pins[1 - clock]
            f |= CLOCKED | (IDLE_CLOCK if clk.idle else 0)
            if data.changes_high:
                f |= CHANGES_HIGH
            if data.changes_low:
                f |= CHANGES_LOW
            if not clk.not9 and clk.not8:
                f |= NINE_BITS
            return f
        f |= IDLE_DATA if self.line_idle else 0
        if self.measured >= MIN_EDGES and self.off_grid <= self.measured >> 5:
            f |= ON_GRID
        if 0 < self.max_low <= 9:
            f |= LOW_LE9
        if self.frame_length() == 10:
            f |= FRAME10
        if self.rate_is(CAN_RATES):
            f |= CAN_RATE
        if self.rate_is(UART_BAUDS):
            f |= UART_RATE
        if self.can_shape:
            f |= CAN_SHAPE
        # only the level that is not idle counts: a gap between two words says nothing about the code
        if self.measured >= 32 and (self.max_low if self.line_idle else self.max_high) <= 2:
            f |= LINE_CODED
        return f

    def finish(self):
        """End listening and decide. (Also called on a long silence, or after DECIDE_EDGES edges.)"""
        for pin in self.pins:
            if pin.width >= pin.shortest << 2:             # a burst cut short by the decision proves nothing
                pin.end_burst()
        if self.burst_units >= 30 and self.burst_run <= 5 and self.quiet >= self.unit * PAUSE_UNITS:
            self.can_shape = True                          # the last frame, ended by silence
        self.done = True

    def result(self):
        features = self.features()
        clock = self.clock_pin()
        signature = match(features)
        out = {"protocol": "unknown", "known": False, "program": None, "features": features, "parameters": {}}
        p = out["parameters"]
        if clock is not None:
            data = self.pins[1 - clock]
            # sample on the edge after which the data does not change: data changing while the clock is low -> rising
            p.update(clock_pin=clock, data_pin=1 - clock, idle_clock=self.pins[clock].idle, sample="rising" if data.changes_low >= data.changes_high else "falling",
                     frame_bits=9 if features & NINE_BITS else 8, half_period=self.pins[clock].shortest)
        elif self.unit != SAT:
            p.update(data_pin=0, idle=self.line_idle, unit=self.unit, frame_length=self.frame_length(),
                     period=max(2, (self.unit + 4) >> 3))      # 8 ticks per bit
        if signature:
            out.update(protocol=signature["name"], known=True, program=signature["program"])
        elif clock is not None and self.pins[1 - clock].edges >= 4 and \
                not (features & CHANGES_HIGH and features & CHANGES_LOW):          # no edge to sample on: unknown
            out.update(protocol="clocked", program="clocked_rx9" if features & NINE_BITS else "clocked_rx")
        elif (clock is None and features & ON_GRID and not features & LINE_CODED
              and self.unit >= 16 and 7 <= self.frame_length() <= 10):
            out.update(protocol="asynchronous", program="uart_rx")
        # recognized, but beyond what the receivers can do: name it and load nothing
        if out["program"] in ("uart_rx", "can_frame_rx_var") and abs(8 * p["period"] - p["unit"]) > p["unit"] >> 5:
            out["program"] = None                          # 8 ticks per bit miss this bit time by more than 3 %
        elif str(out["program"]).startswith("clocked_rx") and p["half_period"] < MIN_HALF_PERIOD:
            out["program"] = None
        return out


# ---- the loader: ROM program + measured parameters -> what is written through the table write port ----

PROGRAM_DIRS = (os.path.join(HERE, "templates"), os.path.join(HERE, "..", "..", "programs"))


def rom_states(name):
    for folder in PROGRAM_DIRS:
        path = os.path.join(folder, name + ".sm")
        if os.path.isfile(path):
            with open(path, encoding="utf-8") as f:
                return smc.parse(f.read())
    raise ValueError("not in the ROM: " + name)


def swap_conditions(states, one, other):
    swap = {smc.CONDS[one]: smc.CONDS[other], smc.CONDS[other]: smc.CONDS[one]}
    for state in states.values():
        state["arcs"] = [(swap.get(c, c), target) for c, target in state["arcs"]]


CAN_SETTINGS = {"stuffing": 1, "stuff_limit": 5, "stuff_only_ones": 0, "crc_width": 15, "crc_poly": 0x4599,
                "crc_init": 0, "crc_residue": 0, "crc_invert": 0}


def image(name, settings, states=None):
    order, rom = rom_states(name)
    _, words = smc.encode(order, states or rom, 5)
    return {"table": [[(w >> (8 * i)) & 0xFF for i in range(7)] for w in words], "settings": settings}


def load(result, pins=LISTEN_PINS):
    """The table and settings the chip would set for a result, as an image for protoemu; None if nothing is loaded.

    `pins` are the pin numbers of the detector's inputs A and B: bidirectional pins, so that a reply can use the same wire.
    Every output pin stays unconnected: the detector only listens.
    """
    name, p = result["program"], result["parameters"]
    if not name:
        return None
    order, states = rom_states(name)
    settings = {}
    if name.startswith("clocked_rx"):
        if p["sample"] == "falling":
            swap_conditions(states, "in2_high", "in2_low")
        settings = {"period": 1, "pin_in": pins[p["data_pin"]], "pin_in2": pins[p["clock_pin"]]}
    elif name == "uart_rx":
        states["WAIT"]["cval"] = p["frame_length"] - 2         # the data bits
        if not p["idle"]:
            swap_conditions(states, "in_low", "in_high")
        settings = {"period": p["period"], "pin_in": pins[0]}
    else:                                                      # can_frame_rx_var
        settings = dict(CAN_SETTINGS, period=p["period"], pin_in=pins[0], resync=1)
    return image(name, settings, states)


def calibrate(first_byte, data_bits=8):
    """The optional calibration: the user's sender sends 0x01 first. Which way round did it arrive? None: neither.

    Two compares and two flip-flops. `first_byte` is the receiver's first byte; words under 8 bits are in its low bits.
    """
    value = first_byte & ((1 << data_bits) - 1)
    if value == 1:
        return "as sent"
    if value == 1 << (data_bits - 1):
        return "mirrored"


# ---- sending: possible only with every safeguard ----

TX_PROGRAMS = {"UART": "uart_tx", "I2C": "i2c_master_arb", "CAN": "can_frame_tx"}      # keyed by the matched signature


def load_tx(result, pins=LISTEN_PINS):
    """The transmitter for a result, open drain; None if sending is never possible for it.

    I2C and CAN are shared wired-AND buses, so it uses the wires listened to. A UART sender drives its wire both ways, and
    pulling it low would fight that driver: the reply goes out on the SECOND pin, for the user to wire to the other side.

    Loading it does not allow it to drive: see TxGate and pad().
    """
    name = TX_PROGRAMS.get(result["protocol"])
    if not (result["known"] and result["program"] and name):
        return None
    p = result["parameters"]
    if name == "i2c_master_arb":
        line = pins[p["data_pin"]]
        # 10 ticks per SCL period, rounded so that we are never faster than the bus was
        settings = {"period": (p["half_period"] + 4) // 5, "pin_line": line, "pin_in": line, "pin_sck": pins[p["clock_pin"]]}
    else:
        line = pins[1] if name == "uart_tx" else pins[0]
        settings = {"period": p["period"], "pin_line": line, "pin_in": line}
        if name == "can_frame_tx":
            settings.update(CAN_SETTINGS, pulse_timeout=88)       # 11 quiet bits before a frame
    return image(name, dict(settings, open_drain=1))


def pad(engine_pulls_low, gate_allows):
    """(output enable, output value) of a pad in automatic mode: it can release the wire or pull it low, nothing else."""
    return (bool(engine_pulls_low and gate_allows), 0)


class TxGate:
    """Keeps watching after detection. `allowed` is true only while ALL of these hold:

    1. the result matched a stored signature (never an inferred protocol),
    2. the last CONFIRM_FRAMES frames all agreed with it (one that does not starts the count again),
    3. the transmit-enable pin is high, and has been low at some time since reset (a switch left on does nothing),
    4. and the pads are open drain by construction (pad()).
    """

    def __init__(self, result, levels=(1, 1)):
        self.protocol = result["protocol"] if result["known"] and load_tx(result) else None
        self.p = result["parameters"]
        self.levels = list(levels)
        self.widths = [0, 0]
        self.count = 0
        self.seen_low = self.enable = False
        self.frame = Frame(self.p.get("frame_length") or 10)
        self.units = self.run_length = self.edges = 0
        self.sub = 0                       # clocks since the last edge of pin A
        self.bad = True                    # the burst under way when watching starts is not whole

    @property
    def allowed(self):
        return bool(self.protocol and self.count >= CONFIRM_FRAMES and self.enable and self.seen_low)

    def segment(self, a, b, enable, n, driving=False):
        """n clocks with the two pins and the enable pin at these levels; `driving`: we are sending, so do not judge."""
        self.enable = bool(enable)
        self.seen_low |= not enable
        for i, level in enumerate((a, b)):
            if level != self.levels[i]:
                if not driving and self.protocol:
                    self.edge(i, level)
                self.levels[i], self.widths[i] = level, 0
            self.widths[i] = sat(self.widths[i] + n)
        if self.widths[0] == SAT and self.widths[1] == SAT:    # 17 ms with nothing: the sender may be gone
            self.count, self.bad = 0, True
        if self.protocol == "UART" and not driving:
            good = self.frame.strobe(mid_bits(self.sub, n, self.p["unit"]), a, 1)
            self.sub += n
            if good is not None:
                self.count = sat(self.count + 1, 31) if good else 0

    def edge(self, pin, level):
        width = self.widths[pin]
        if self.protocol == "I2C":
            if pin != self.p["clock_pin"]:
                return
            half = self.p["half_period"]
            if width >= half << 2:                                     # a gap ended a transaction
                self.count = sat(self.count + 1, 31) if not self.bad and self.edges % 18 == 2 else 0
                self.edges, self.bad = 0, False
            elif width < half - (half >> 2):                           # faster than the bus we matched
                self.count, self.bad = 0, True
            self.edges = sat(self.edges + 1, 255)
            return
        if pin != 0:
            return
        unit = self.p["unit"]
        units, rest = divmod(width + (unit >> 1), unit)                # the unit counter of the detector
        off_grid = units == 0 or (units < PAUSE_UNITS and abs(rest - (unit >> 1)) > unit >> 2)
        if self.protocol == "UART":
            self.sub = 0
            if off_grid:
                self.count = 0
            self.frame.edge(level, 1)
        elif units >= PAUSE_UNITS and self.levels[0] == 1:             # CAN: a pause ended a frame
            good = not self.bad and self.units >= 30 and self.run_length <= 5
            self.count = sat(self.count + 1, 31) if good else 0
            self.units, self.run_length, self.bad = 0, 0, False
        else:
            if off_grid:
                self.count, self.bad = 0, True
            self.units = sat(self.units + units, 63)
            self.run_length = max(self.run_length, min(units, 15))
