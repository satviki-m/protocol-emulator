"""Cycle-level reference model of the on-chip protocol detector (docs/autodetect.md). The RTL is to be checked against it.

Every variable of `Detector` stands for a hardware register: counters and timers that saturate, flags, and comparisons
with constants. There is no edge buffer, no division and no multiplication by a variable (the few `*` and `//` by
constants are shifts and adds). `segment(a, b, n)` means "the two pins hold these levels for n clocks"; `step(a, b)` is
one clock. Inputs are assumed to have passed the two flip-flops and the glitch filter.

The detector listens, computes a 16-bit feature word, and compares it with stored signatures (mask, value). If one MATCHES,
its receiver is loaded. Without a match it tries to INFER a way to receive: a generic clocked or asynchronous program from
ROM, filled in with the measured parameters. Failing that the answer is UNKNOWN.

A match is only a candidate. Once the receiver runs, `Checker` judges every frame against the rules of the protocol. The
protocol is KNOWN while enough frames in a row have passed and none has failed since. If frames keep failing, the detector
goes back to listening.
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
KNOWN_FRAMES = 15            # good asynchronous frames in a row before the protocol is called known ...
KNOWN_BURSTS = 4             # ... clocked bursts between two gaps, or CAN frames with a good checksum
STRIKES = 15                 # failures without becoming known in between: listen again
MIN_HALF_PERIOD = 8          # clocks: the generic clocked receiver needs about this much per half clock period
BREAK_UNITS = 12               # the line held at the other level this long is a break (LIN, DMX512), not a bad frame
PAUSE_UNITS = 11               # an idle pulse this long is a pause (8 data bits and parity of 0 are 10 units)
FRAME_LENGTHS = (7, 8, 9, 10, 11, 12)   # start + 5..10 bits + stop, tried side by side
FRAMES_NEEDED = 12             # good frames in a row before a frame length is believed
SLOW_FILTER_CLOCKS = 64    # every second attempt after an "unknown" one: longer spikes are ignored
FILTER_CLOCKS = 4              # the glitch filter: a new level is believed once it has lasted this long

# ---- feature bits ----
(CLOCKED, IDLE_DATA, IDLE_CLOCK, CHANGES_HIGH, CHANGES_LOW, ON_GRID, LOW_LE9, FRAME10,
 LEAD_NEC, LEAD_1WIRE, PRESENCE, CAN_RATE, UART_RATE, CAN_SHAPE, LINE_CODED, NINE_BITS) = (1 << i for i in range(16))
# Some bits say something else when no input is a clock (or when one is), where they would be empty otherwise:
PULSE_CELLS, RUNS_1_2, TWO_WIRE, BREAK = IDLE_CLOCK, CHANGES_HIGH, CHANGES_LOW, NINE_BITS      # CLOCKED is 0
ELEVEN_BITS = CAN_SHAPE                                                                         # CLOCKED is 1
# FRAME10: a UART frame, 10 bits, or 11 whose last data bit is a parity bit that is always right

UART_BAUDS = (1200, 2400, 4800, 9600, 19200, 31250, 38400, 57600, 115200, 230400, 250000, 460800, 921600, 1000000)
CAN_RATES = (125000, 250000, 500000, 1000000)


def rate_windows(clock=60000000):
    """[(lowest, highest, is CAN, tick period, bit rate)]: the measured bit times (in clocks) within 3 % of a standard rate,
    and the clocks per tick (8 ticks per bit) to receive each with: that of the exact rate, not of the measurement, unless
    rounding it to half clocks puts it over 1/30 from what was measured. Then one that is within 1/30 of both; if there is
    none, the measurement is not taken for this rate."""
    windows = []
    for rate, can in [(r, False) for r in UART_BAUDS] + [(r, True) for r in CAN_RATES]:
        exact = clock / rate
        for unit in range(-(-97 * clock // (100 * rate)), 103 * clock // (100 * rate) + 1):
            bits = [4 * int(aim / 4 + 0.5) for aim in (exact, unit)]
            good = [b for b in bits if max(abs(b - unit) / unit, abs(b - exact) / exact) <= 1 / 30]
            if not good:
                continue
            row = (can, good[0] / 8, rate)
            if windows and windows[-1][2:] == row:
                windows[-1] = (windows[-1][0], unit) + row
            else:
                windows.append((unit, unit) + row)
    return windows


RATE_WINDOWS = rate_windows()


def _sig(name, ones, zeros, program):
    """A signature: the features that must be 1, those that must be 0 (all others are ignored), and the ROM program."""
    return {"name": name, "mask": ones | zeros, "value": ones, "program": program}


_SPI = CLOCKED
# No features can match two of them, so the order does not matter.
SIGNATURES = (                                                     # tried one per clock
    _sig("NEC infrared", LEAD_NEC, CLOCKED, None),
    _sig("1-Wire", LEAD_1WIRE | PRESENCE, CLOCKED | ON_GRID | LEAD_NEC | PULSE_CELLS | TWO_WIRE, None),
    _sig("I2C", CLOCKED | IDLE_CLOCK | CHANGES_HIGH | CHANGES_LOW | NINE_BITS, 0, "clocked_rx9"),
    _sig("SPI mode 0", _SPI | CHANGES_LOW, IDLE_CLOCK | CHANGES_HIGH | NINE_BITS, "clocked_rx"),
    _sig("SPI mode 1", _SPI | CHANGES_HIGH, IDLE_CLOCK | CHANGES_LOW | NINE_BITS, "clocked_rx"),
    _sig("SPI mode 2", _SPI | IDLE_CLOCK | CHANGES_HIGH, CHANGES_LOW | NINE_BITS | ELEVEN_BITS, "clocked_rx"),
    _sig("SPI mode 3", _SPI | IDLE_CLOCK | CHANGES_LOW, CHANGES_HIGH | NINE_BITS, "clocked_rx"),
    _sig("CAN", IDLE_DATA | ON_GRID | CAN_RATE | CAN_SHAPE, CLOCKED | LINE_CODED | FRAME10 | LEAD_NEC | PULSE_CELLS | TWO_WIRE,
         "can_frame_rx_var"),
    _sig("UART", IDLE_DATA | ON_GRID | UART_RATE | FRAME10 | LOW_LE9, CLOCKED | LINE_CODED | LEAD_NEC, "uart_rx"),
    # named only: no receiver is loaded
    _sig("PS/2", CLOCKED | IDLE_CLOCK | CHANGES_HIGH | ELEVEN_BITS, CHANGES_LOW | NINE_BITS, None),
    _sig("WS2812", PULSE_CELLS, CLOCKED | FRAME10 | LEAD_NEC | TWO_WIRE, None),
    _sig("USB low-speed", TWO_WIRE, CLOCKED | FRAME10 | LEAD_NEC, None),
    _sig("Manchester", ON_GRID | LINE_CODED | RUNS_1_2, CLOCKED | FRAME10 | LEAD_NEC | PULSE_CELLS | TWO_WIRE, None),
)


def full_name(result):
    """The name to show for a result. MIDI, LIN and DMX512 are a UART on the wire; what tells them apart is the bit rate
    and whether the line is held low for longer than a frame (a break). This is a hint: any UART may do the same."""
    unit = result["parameters"].get("unit", 0)
    if result["protocol"] == "UART" and result["program"] == "uart_rx":
        if 1862 <= unit <= 1978 and not result["break"]:
            return "MIDI"
        if result["break"] and 233 <= unit <= 247:
            return "DMX512"
        if result["break"] and unit >= 2910:                   # 20 kbit/s at most
            return "LIN"
    return result["protocol"]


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
        self.burst18 = 0               # the same, modulo 18, and counted afresh after a repeated START
        self.start = False             # since this pin's latest edge the other one fell while this one was high
        self.eleven = self.not11 = False       # some burst was 11 clock pulses (PS/2) / was not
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
        self.burst18 = 1 if self.start and self.nines() else (self.burst18 + 1) % 18
        self.burst += 1
        self.start = False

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
            self.not9 |= not self.nines()
            self.eleven |= self.burst == 22
            self.not11 |= self.burst != 22
        self.burst = self.burst18 = 0

    def nines(self):
        """I2C: START and STOP add two edges to the 9 clocks per byte. A lone clock pulse is no message."""
        return self.burst18 == 2 and self.burst != 2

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
        self.held = False              # not idle from the start edge past the stop bit: a break, or a bad frame?
        self.odd = 0                   # parity of the bits of this frame so far
        self.parity = self.same = 0    # parity of the latest good frame, and how many in a row had it (11-bit trial only)

    def strobe(self, count, level, idle, before=-1):
        """`count` mid-bit strobes with the line at `level`. True / False if a frame ended here, good or not.

        `before`: how many strobes there were since the latest edge. If that is all the frame has had, it is one long
        pulse. Whether that is a break shows when it ends: see `released`."""
        if not self.running:
            return None
        self.odd ^= min(count, self.length - 1 - self.bits) & level           # those that are not the stop bit
        whole = self.bits == before
        if self.bits + count < self.length:
            self.bits += count
            return None
        self.running, self.bits = False, 0                         # this strobe is the middle of the stop bit
        good = level == idle
        self.held = whole and not good
        if not self.held:
            self.streak = sat(self.streak + 1, 15) if good else 0  # bad: wrong length, or misaligned
        self.same = 0 if not good else sat(self.same + 1, 15) if self.same and self.odd == self.parity else 1
        self.parity = self.odd
        self.best = max(self.best, self.streak)
        return good

    def released(self, units):
        """An edge, after a pulse of `units`. True: it was a break. False: it was a bad frame. None: neither."""
        if self.held:
            self.held = False
            if units >= BREAK_UNITS:
                return True
            self.streak = 0
            return False
        return None

    def edge(self, level, idle):
        if not self.running and level != idle:
            self.running, self.bits, self.odd = True, 0, 0


def mid_bits(since_edge, n, unit):
    """How often the middle of a bit is passed in n clocks that start `since_edge` clocks after an edge."""
    half = unit >> 1
    return (since_edge + n - half) // unit - (since_edge - half) // unit


class Detector:
    def __init__(self, clock_hz=60000000, levels=(1, 1)):
        self.clock = clock_hz
        self.pins = [Pin(levels[0]), Pin(levels[1])]
        self.done = False
        self.clocks = 0              # listened to so far
        self.quiet = 0
        # long low pulses of pin A, against absolute times
        self.lead = 0
        self.release = 0             # how long the latest high pulse of pin A lasted
        self.wide_low = False        # a low between 240 and 440 us has been seen: not 1-Wire, whose lows never are
        self.short_low = False       # a low under 15 us has been seen: 1-Wire has them, a UART slow enough to mimic it not
        # asynchronous measurement of pin A
        self.unit = SAT
        self.line_idle = 1          # input A's level in its latest pause; high until one is seen
        # WS2812: every high pulse and the low after it make a cell of a fixed length
        self.high = 0                # the latest high pulse of pin A, up to 127 clocks
        self.cells, self.bad_cell, self.short_high, self.long_high = 0, False, False, False
        # USB: the two wires are opposite, change together, and are both low for two bits at the end of a packet
        self.stable = 7              # clocks since the latest edge on either pin, up to 7
        self.swaps = self.both_high = 0          # changed to the other of the two opposite states; both wires high
        self.last_state, self.both_low, self.end_seen = levels[0], 0, False
        self.restart_measurement()

    def restart_measurement(self):
        self.off_grid = 0
        self.max_low = self.max_high = 0
        self.burst_units = self.burst_run = 0
        self.can_shape = False
        self.idle_sure = False       # a pause at the idle level has been seen: a long pulse of the other one is a break
        self.break_seen = False
        self.idle_3_5 = False        # an idle pulse of 3 to 5 units was seen
        self.ones_since = None       # 1-unit pulses since the latest 2-unit one (None: something else came between)
        self.code_broken = False     # Manchester has an edge in the middle of every bit, so that number is always even
        self.code_good = 0           # how often it was 2, 4, 6 ...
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
        self.two_wires(any(changed), a, b, n)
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
        if DECIDE_EDGES in (self.pins[0].edges, self.pins[1].edges):
            n = 1                                          # the chip stops listening a clock after this edge
        self.clocks += n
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
                other.start |= not changed[1 - i] and other.level == 1 and pin.level == 0
                pin.count_change(other.level)

    def two_wires(self, changed, a, b, n):
        if changed:
            if self.pins[0].level == self.pins[1].level == 0:
                self.end_seen |= 60 <= self.both_low <= 100              # 80 clocks at 1.5 Mbit/s
            self.stable = self.both_low = 0
        if self.stable < 5 <= self.stable + n:                          # both have settled
            if a != b:
                self.swaps = sat(self.swaps + (a != self.last_state), 31)
                self.last_state = a
            elif a:
                self.both_high = sat(self.both_high + 1, 3)
        self.stable = sat(self.stable + n, 7)
        if a == b == 0:
            self.both_low = sat(self.both_low + n, 127)

    def cell(self, level, width):
        """A pulse of pin A ended. A low of 10 us or more is the pause after which the LEDs show their colours."""
        if level:
            self.high = sat(width, 127)
        elif self.high and width < 600:
            if 60 <= self.high + width <= 90 and 10 <= self.high <= 66:
                self.cells = sat(self.cells + 1, 31)
            else:
                self.bad_cell = True
            self.short_high |= self.high <= 30
            self.long_high |= self.high >= 34

    def run_units(self, n):
        """Count the present pulse of pin A in units, and run the frame trials."""
        pin = self.pins[0]
        if self.unit == SAT:
            return
        strobes = mid_bits(self.sub, n, self.unit)
        before = self.units + (self.sub >= self.unit >> 1)     # strobes since the latest edge
        self.sub += n
        whole = self.sub // self.unit                      # one subtraction per clock in hardware
        self.units, self.sub = sat(self.units + whole, 63), self.sub - whole * self.unit
        if strobes:
            for frame in self.frames:
                frame.strobe(strobes, pin.level, self.line_idle, before)

    def edge_a(self, level):
        pin = self.pins[0]
        ended, width = pin.level, pin.width
        rounded = self.units + (self.sub + self.sub >= self.unit)
        broke = [frame.released(rounded) for frame in self.frames]
        if pin.edges:                                      # a complete pulse ended
            self.cell(ended, width)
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
                self.break_seen |= broke[FRAME_LENGTHS.index(10)] is True
        for frame in self.frames:
            frame.edge(level, self.line_idle)
        self.sub = self.units = 0

    def measure(self, level, width):
        """The pulse that just ended, in units: `units` whole ones and `sub` clocks."""
        rounded = self.units + (self.sub + self.sub >= self.unit)
        remainder = min(self.sub, self.unit - self.sub)
        pause = rounded >= PAUSE_UNITS
        near = remainder <= self.unit >> 2
        self.measured = sat(self.measured + 1, 255)
        if rounded == 1 and near:   # the shortest pulse reads low under jitter: average eight
            self.ones_total, self.ones = self.ones_total + width, self.ones + 1
            if self.ones == 8:
                self.unit, self.ones_total, self.ones = (self.ones_total + 4) >> 3, 0, 0
        if not pause and rounded <= 15 and not near:
            self.off_grid = sat(self.off_grid + 1, 15)
        if rounded >= 3:
            self.ones_since = None
        elif rounded == 2:
            if self.ones_since:
                if self.ones_since & 1:
                    self.code_broken = True
                else:
                    self.code_good += 1
            self.ones_since = 0
        elif self.ones_since is not None:
            self.ones_since += 1
        if pause:
            if level == self.line_idle:
                self.idle_sure = True
            elif not self.idle_sure and max(f.best for f in self.frames) < FRAMES_NEEDED:
                self.line_idle = level                     # the trials so far assumed the other polarity
                self.frames = [Frame(n) for n in FRAME_LENGTHS]
                self.idle_3_5 = False
            if self.burst_units >= 30 and self.burst_run <= 5:
                self.can_shape = True
            self.burst_units = self.burst_run = 0
            return
        self.burst_units = sat(self.burst_units + rounded, 63)
        self.burst_run = max(self.burst_run, min(rounded, 15))
        if level == self.line_idle:
            self.idle_3_5 |= 3 <= rounded <= 5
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

    def rate(self, can):
        """The clocks per tick (8 ticks per bit) if the unit is within 3 % of a standard UART / CAN rate."""
        for lowest, highest, is_can, period, _ in RATE_WINDOWS:
            if lowest <= self.unit <= highest and is_can == can:
                return period

    def frame_length(self):
        """The length with the longest unbroken run of good frames, the shortest of them on a tie."""
        best = max(self.frames, key=lambda f: f.best)             # max() keeps the first of equals: the shortest
        reached = {f.length for f in self.frames if f.best == best.best}
        length = 11 if 11 in reached and 10 not in reached else best.length   # 8E1 (11) also passes as shorter frames
        return length if best.best >= FRAMES_NEEDED else 0

    def parity(self):
        """0 even, 1 odd; None if the last bit of 11-bit frames is not a parity bit."""
        frame = self.frames[FRAME_LENGTHS.index(11)]
        return frame.parity if frame.same >= FRAMES_NEEDED else None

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
            if clk.eleven and not clk.not11:
                f |= ELEVEN_BITS
            return f
        f |= IDLE_DATA if self.line_idle else 0
        if self.measured >= MIN_EDGES and self.off_grid <= self.measured >> 5:
            f |= ON_GRID
        length = self.frame_length()
        if 0 < self.max_low <= (10 if length == 11 else 9):
            f |= LOW_LE9
        if length == 10 or (length == 11 and self.parity() is not None):
            f |= FRAME10
        if self.rate(can=True):
            f |= CAN_RATE
        if self.rate(can=False):
            f |= UART_RATE
        if self.can_shape:
            f |= CAN_SHAPE
        # only the level that is not idle counts: a gap between two words says nothing about the code
        if self.measured >= 32 and (self.max_low if self.line_idle else self.max_high) <= 2:
            f |= LINE_CODED
            if (self.max_low if self.line_idle else self.max_high) == 2 and self.code_good >= 3 and not self.code_broken and \
                    not self.idle_3_5 and not length:
                f |= RUNS_1_2
        if self.cells >= 20 and not self.bad_cell and self.short_high and self.long_high:
            f |= PULSE_CELLS
        if self.swaps >= 24 and self.both_high <= 1 and self.end_seen and 38 <= self.unit <= 42:
            f |= TWO_WIRE
        if self.break_seen:
            f |= BREAK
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
        out = {"protocol": "unknown", "matched": False, "known": False, "program": None, "features": features, "parameters": {},
               "break": clock is None and self.break_seen}
        p = out["parameters"]
        if clock is not None:
            data = self.pins[1 - clock]
            # sample on the edge after which the data does not change: data changing while the clock is low -> rising
            p.update(clock_pin=clock, data_pin=1 - clock, idle_clock=self.pins[clock].idle, sample="rising" if data.changes_low >= data.changes_high else "falling",
                     frame_bits=9 if features & NINE_BITS else 8, half_period=self.pins[clock].shortest)
        elif self.unit != SAT:
            p.update(data_pin=0, idle=self.line_idle, unit=self.unit, frame_length=self.frame_length(),
                     period=(self.unit + 2 >> 2) / 2)      # 8 ticks per bit
        if signature:
            out.update(protocol=signature["name"], matched=True, program=signature["program"])
            if signature["name"] in ("UART", "CAN"):           # the exact rate, not the measured one
                p["period"] = self.rate(can=signature["name"] == "CAN")
            if signature["name"] == "UART" and p["frame_length"] == 11:
                out["program"], p["parity"] = "uart_rx_parity", self.parity()
        elif clock is not None and self.pins[1 - clock].edges >= 4 and \
                not (features & CHANGES_HIGH and features & CHANGES_LOW):          # no edge to sample on: unknown
            out.update(protocol="clocked", program="clocked_rx9" if features & NINE_BITS else "clocked_rx")
        elif (clock is None and features & ON_GRID and not features & LINE_CODED
              and self.unit >= 16 and 7 <= self.frame_length() <= 10):
            out.update(protocol="asynchronous", program="uart_rx")
        # recognized, but beyond what the receivers can do: name it and load nothing
        if not signature and out["program"] == "uart_rx" and abs(8 * p["period"] - p["unit"]) > p["unit"] >> 5:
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
    elif name == "uart_rx_parity":
        settings = {"period": p["period"], "pin_in": pins[0], "crc_width": 1, "crc_poly": 1, "crc_init": 0,
                    "crc_residue": p["parity"], "crc_invert": 0}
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


# ---- is it really that protocol? ----

class Checker:
    """Judges the traffic once a receiver runs.

    A frame passes if
      uart_rx, uart_rx_parity   its stop bit is idle, its parity is right, every edge is on the grid of the bit time that
                                was loaded (not the one measured), and the receiver delivered the same byte as is read
                                here, where every edge sets the timing right again (it uses only the start bit's). This
                                is known when the next frame starts. A break (uart_rx only) is neither good nor bad,
      clocked_rx                the burst of clocks between two gaps is a multiple of 8 and the data moved only in the half
                                of the clock in which it may,
      clocked_rx9               the burst is a multiple of 9 clocks and one more edge pair (START and STOP), and the data
                                moved while the clock was high only for these two,
      can_frame_rx_var          the CRC is right, with no stuffing error.
    """

    def __init__(self, result, levels):
        self.program, self.p = result["program"], result["parameters"]
        self.matched = result["matched"]
        self.levels, self.widths = list(levels), [0, 0]
        self.good = self.strikes = 0
        self.unit = int(8 * self.p["period"]) if "unit" in self.p else SAT
        # asynchronous
        self.frame = Frame(self.p.get("frame_length") or 10)
        self.sub = 0
        self.break_seen = False
        self.byte = 0                      # the data bits of this frame, read in the middle of each
        self.stopped = self.same = False   # its stop bit was right; the receiver delivered this byte
        self.receiver = UartReceiver(self.p) if self.program.startswith("uart") else None
        self.can = CanFrames(self.unit) if self.program == "can_frame_rx_var" else None
        # clocked
        self.spoiled = True                # something is wrong with the burst under way, or it is not whole
        self.burst18 = self.burst = 0
        self.pending = False               # the latest data edge has not been counted in either half of the clock
        self.late = self.start = False     # since the clock's edge the data moved where it must not / fell while high

    @property
    def needed(self):
        return KNOWN_FRAMES if self.program.startswith("uart") else KNOWN_BURSTS

    @property
    def known(self):
        return self.matched and self.good >= self.needed

    @property
    def failed(self):
        return self.strikes >= STRIKES

    def judge(self, good, strike=True):
        self.good = sat(self.good + 1, CONFIRM_FRAMES) if good else 0
        if self.good >= self.needed:
            self.strikes = 0
        elif not good and strike:
            self.strikes = sat(self.strikes + 1, STRIKES)

    def segment(self, a, b, n):
        changed = [a != self.levels[0], b != self.levels[1]]
        if self.program.startswith("clocked"):
            self.clocked(changed, (a, b), n)
        elif self.can:
            good = self.can.segment(a, n)
            if good is not None:
                self.judge(good)
        else:
            self.uart(changed[0], a, n)
        for i, level in enumerate((a, b)):
            if changed[i]:
                self.levels[i], self.widths[i] = level, 0
            self.widths[i] = sat(self.widths[i] + n)
        if self.widths == [SAT, SAT]:                      # 17 ms with nothing: before sending, confirm again
            self.good = min(self.good, self.needed)

    def uart(self, changed, level, n):
        idle, frame = self.p["idle"], self.frame
        bits = self.receiver.bits
        if changed:
            units, rest = divmod(self.widths[0] + (self.unit >> 1), self.unit)
            broke = frame.released(units)
            self.break_seen |= broke is True
            off_grid = units == 0 or (units < PAUSE_UNITS and abs(rest - (self.unit >> 1)) > self.unit >> 2)
            starts = not frame.running and level != idle
            if off_grid or broke is False or (starts and self.stopped):
                self.judge(self.same and not off_grid and broke is not False)
            self.sub = 0
            if starts:
                self.stopped = self.same = False
            frame.edge(level, idle)
        # the middles of bits in these n clocks, and what the receiver delivers in between
        delivered = self.receiver.segment(level, n)
        first = (self.unit >> 1) - self.sub
        times = range(first if first >= 0 else first % self.unit, n, self.unit) if frame.running else ()
        before = (self.sub + self.unit - (self.unit >> 1)) // self.unit
        for i, t in enumerate(times):
            if delivered and delivered[0] < t:
                self.same, delivered = self.agrees(delivered[1]), None
            if 1 <= frame.bits <= bits:
                self.byte = (self.byte << 1 | level) & ((1 << bits) - 1)
            good = frame.strobe(1, level, idle, before + i if self.program == "uart_rx" else -1)
            if good is not None:
                self.stopped = good and (self.program == "uart_rx" or frame.odd == self.p["parity"])
                if not self.stopped and not frame.held:
                    self.judge(False)
                break
        if delivered:
            self.same = self.agrees(delivered[1])
        self.sub += n

    def agrees(self, byte):
        """The receiver delivered this byte: is it the one read here, with all its bits?"""
        return (not self.frame.running or self.frame.bits > self.receiver.bits) and byte == self.byte

    def clocked(self, changed, now, n):
        c, d, half = self.p["clock_pin"], self.p["data_pin"], self.p["half_period"]
        if changed[c]:
            self.clock_edge(self.widths[c], half)
        if self.pending and changed[d]:                    # the data edge before this one was never counted
            self.data_moved(self.levels[c], 1 - now[d])
        age = 0 if changed[d] else self.widths[d]
        self.pending |= changed[d]
        if self.pending and (changed[c] or age + n >= half >> 2):
            self.data_moved(now[c], now[d] or changed[c])

    def data_moved(self, clock, data):
        """An edge within a quarter half period before the clock's belongs to that edge."""
        self.pending = False
        nine = self.program == "clocked_rx9"
        self.late |= clock == (nine or self.p["sample"] == "rising")
        self.start |= clock and not data

    def clock_edge(self, width, half):
        nine = self.program == "clocked_rx9"
        nines = self.burst18 == 2 and self.burst != 2
        again = nine and self.start and nines                  # a repeated START
        if width >= half << 2:                                             # a gap: a burst has ended
            whole = nines if nine else self.burst % 16 == 0
            if self.burst and not self.spoiled:
                self.judge(whole, strike=nine)
            self.burst = self.burst18 = 0
            self.spoiled = again = False
        elif width < half - (half >> 2) or (self.late and not again):
            if not self.spoiled:
                self.judge(False)
            self.spoiled = True
        self.burst += 1
        self.burst18 = 1 if again else (self.burst18 + 1) % 18
        self.late = self.start = False


class UartReceiver:
    """What uart_rx and uart_rx_parity make of the line: when they sample, in ticks that do not follow the edges."""

    def __init__(self, p):
        self.period, self.idle = p["period"], p["idle"]
        self.bits = 8 if "parity" in p else p["frame_length"] - 2
        self.samples = p["frame_length"] - 2                   # data and parity bits
        self.clock, self.count, self.byte = 0, None, 0         # count: samples taken, None: waiting for a start bit
        self.due = 0                                           # the tick of the next look at the line
        self.error = False                                     # there was no stop bit: wait for the line to be idle

    def segment(self, level, n):
        """n clocks at this level: (clock, byte) if a byte was delivered in them. Never two: a byte has edges."""
        start, end, out = self.clock, self.clock + n, None
        self.clock = end
        if self.error and level != self.idle:
            return None
        self.error = False
        if self.count is None:
            self.due = max(self.due, int(-(-start // self.period)))
        while self.due * self.period < end:
            now = self.due * self.period - start
            if self.count is None:
                if level == self.idle:
                    break
                self.count, self.due = -1, self.due + 3
            elif self.count < 0:                               # still low: a real start bit
                self.count, self.byte = (0, 0) if level != self.idle else (None, 0)
                self.due += 8 if self.count == 0 else 1
            elif self.count < self.samples:
                if self.count < self.bits:
                    self.byte = self.byte << 1 | level
                self.count += 1
                self.due += 8 + (self.count == self.samples)
            else:                                              # a tick after the time of a sample: the stop bit
                self.count, self.due = None, self.due + 1
                if level != self.idle:
                    self.error = True
                    break
                out = (now, self.byte)
        return out


class CanFrames:
    """What the CAN receiver reports: for each frame, did the checksum fit, with no stuffing error?"""

    def __init__(self, unit):
        self.unit, self.level, self.since = unit, 1, 0
        self.bits, self.quiet = None, 0            # the bits since the start of frame; how many recessive ones when idle

    def segment(self, a, n):
        if a != self.level:
            self.level, self.since = a, 0
            if a == 0 and self.bits is None and self.quiet >= 6:
                self.bits, self.run, self.stuffed = [], 0, False
        count, out = mid_bits(self.since, n, self.unit), None
        self.since += n
        for _ in range(min(count, 200)):
            if self.bits is None:
                self.quiet = self.quiet + 1 if a else 0
                continue
            ok = self.bit(a)
            if ok is not None:
                out, self.bits, self.quiet = ok, None, 0
        return out

    def bit(self, b):
        bits = self.bits
        if self.run == 5:                          # a stuff bit
            self.stuffed |= b == self.last
            self.run, self.last = 1, b
            return None
        self.run = self.run + 1 if bits and b == self.last else 1
        self.last = b
        bits.append(b)
        if len(bits) < 19:
            return None
        data = 0 if bits[12] else 8 * min(8, int("".join(map(str, bits[15:19])), 2))
        if len(bits) == 19 + data + 15:
            crc = 0
            for x in bits:
                top = crc >> 14 ^ x
                crc = crc << 1 & 0x7FFF ^ (0x4599 if top else 0)
            return crc == 0 and not self.stuffed
        return None


# ---- sending: possible only with every safeguard ----

TX_PROGRAMS = {"UART": "uart_tx", "I2C": "i2c_master_arb", "CAN": "can_frame_tx"}      # keyed by the matched signature


def load_tx(result, pins=LISTEN_PINS):
    """The transmitter for a result, open drain; None if sending is never possible for it.

    I2C and CAN are shared wired-AND buses, so it uses the wires listened to. A UART sender drives its wire both ways, and
    pulling it low would fight that driver: the reply goes out on the SECOND pin, for the user to wire to the other side.

    Loading it does not allow it to drive: see TxGate and pad().
    """
    name = TX_PROGRAMS.get(result["protocol"])
    if not (result["matched"] and result["program"] and name) or result["program"] == "uart_rx_parity":
        return None                                            # (the UART transmitter sends no parity)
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
    """Decides whether we may send. `allowed` is true only while ALL of these hold:

    1. the result matched a stored signature (never an inferred protocol),
    2. the last CONFIRM_FRAMES frames all passed the Checker,
    3. the transmit-enable pin is high, and has been low at some time since reset (a switch left on does nothing),
    4. and the pads are open drain by construction (pad()).
    """

    def __init__(self, result, levels=(1, 1)):
        self.may_send = load_tx(result) is not None
        self.checker = Checker(result, levels) if result["program"] else None
        self.seen_low = self.enable = False

    @property
    def allowed(self):
        return bool(self.may_send and self.checker.good >= CONFIRM_FRAMES and self.enable and self.seen_low)

    def segment(self, a, b, enable, n):
        """n clocks with the two pins and the enable pin at these levels."""
        self.enable = bool(enable)
        self.seen_low |= not enable
        if self.checker:
            self.checker.segment(a, b, n)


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
        self.protocol = result["protocol"] if result["matched"] and load_tx(result) else None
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
