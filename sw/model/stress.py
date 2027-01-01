#!/usr/bin/env python3
"""Stress the protocol detector model with random traffic and count how often it is right, silent or wrong.

    python sw/model/stress.py [cases per protocol and condition, default 100] [first seed, default 0] [--detail]

Every case is scored as one of:
    right      the right answer, with settings that would receive the traffic
    unknown    no receiver loaded and nothing claimed (safe)
    guess      a wrong receiver loaded, or a wrong name, flagged as inferred
    LIE        at any moment flagged KNOWN with a wrong name or wrong settings (the number that must be 0)

The waveforms are synthetic. Nothing here says how a real wire behaves.
"""
import collections
import multiprocessing
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import autodetect  # noqa: E402
import can_frame  # noqa: E402

CLOCK = 60000000
US = CLOCK // 1000000                       # all times below are in clocks
BAUDS = (9600, 19200, 38400, 57600, 115200, 230400, 460800)
OFF_BAUDS_MARGIN = 0.06                     # made-up bit times stay this far from every standard rate


class Wave:
    """Two wires, `a` and `b`: levels changed at increasing times."""

    def __init__(self, a=1, b=1):
        self.t = 0.0
        self.initial = (a, b)
        self.now = [a, b]
        self.changes = []                   # (time, pin, level)

    def set(self, pin, level):
        if level != self.now[pin]:
            self.changes.append((self.t, pin, level))
            self.now[pin] = level

    def wait(self, clocks):
        self.t += clocks


def runs_of(wave, rng, jitter=0.0, skip=0, edges=None):
    """(a, b, clocks) runs. `skip`: start listening after that many changes; `edges`: stop after that many."""
    changes = sorted((max(0, round(t + rng.uniform(-jitter, jitter))), pin, level) for t, pin, level in wave.changes)
    levels = list(wave.initial)
    for _, pin, level in changes[:skip]:
        levels[pin] = level
    last = changes[skip - 1][0] if skip else 0
    changes = changes[skip:][:edges]
    runs = []
    for when, pin, level in changes:
        if when > last:
            runs.append([levels[0], levels[1], when - last])
            last = when
        levels[pin] = level
    runs.append([levels[0], levels[1], 2 * autodetect.SAT])      # silence: the detector decides
    return runs


def whole_messages(wave, edges, unit):
    """How many of the first `edges` changes to keep so that the sender stops between two messages, not inside one."""
    times = sorted(t for t, _, _ in wave.changes)
    for n in range(min(edges, len(times) - 1), 1, -1):
        if times[n] - times[n - 1] > 8 * unit:
            return n
    return edges                                                     # no pause at all: cut where it falls


def add_spikes(runs, rng, shortest, longest, every):
    """Invert one wire for a few clocks, about once per `every` runs."""
    out = []
    for a, b, n in runs:
        width = rng.randint(shortest, longest)
        if rng.random() < 1.0 / every and width + 2 < n < autodetect.SAT:
            at, pin = rng.randint(1, n - width - 1), rng.randrange(2)
            spike = [a, b, width]
            spike[pin] ^= 1
            out += [[a, b, at], spike, [a, b, n - at - width]]
        else:
            out.append([a, b, n])
    return out


# ---------------------------------------------------------------- traffic: each returns (wave, truth, unit in clocks)

def async_wave(words, bit, data_bits, idle=1, msb_first=False, parity=False, stop=1, gap=lambda: 0):
    wave = Wave(a=idle)
    wave.wait(20 * bit)
    order = range(data_bits - 1, -1, -1) if msb_first else range(data_bits)
    for word in words:
        levels = [1 - idle] + [(word >> i) & 1 for i in order]
        if parity:
            levels.append(sum(levels[1:]) & 1)
        for level in levels + [idle] * stop:
            wave.set(0, level)
            wave.wait(bit)
        wave.wait(gap() * bit)
    return wave


def uart(rng, data_bits=8, parity=False, style=None):
    baud = rng.choice(BAUDS)
    bit = CLOCK / baud * rng.uniform(0.985, 1.015)
    style = style or rng.choice(("bursts", "back to back", "text"))
    if style == "text":
        words = [ord(rng.choice("abcdefgh ABCD0123456789.,:\r\n")) for _ in range(150)]
    else:
        words = [rng.randrange(256) for _ in range(150)]
    gap = {"back to back": lambda: 0, "text": lambda: rng.choice((0, 0, 0, 30)),
           "bursts": lambda: 30 if rng.random() < 0.2 else rng.choice((0, 1))}[style]
    frame = data_bits + (3 if parity else 2)
    truth = {"protocol": "UART", "frame_length": frame, "idle": 1, "bit": bit}
    return async_wave(words, bit, data_bits, parity=parity, gap=gap), truth, bit


def made_up_async(rng):
    while True:
        bit = 10 ** rng.uniform(1.5, 4.0) * 1.0                      # 32 to 10000 clocks
        if all(abs(CLOCK / bit / baud - 1) > OFF_BAUDS_MARGIN
               for baud in autodetect.UART_BAUDS + autodetect.CAN_RATES):
            break
    data_bits, idle = rng.randint(5, 8), rng.randrange(2)
    words = [rng.randrange(1 << data_bits) for _ in range(150)]
    wave = async_wave(words, bit, data_bits, idle, msb_first=True, gap=lambda: rng.choice((0, 0, 1, 2, 14)))
    return wave, {"protocol": "asynchronous", "frame_length": data_bits + 2, "idle": idle, "bit": bit}, bit


def clocked_wave(words, half, bits, idle_clock, late_data, pause):
    """Clock on wire b, data on a. `late_data`: the data changes after the first edge of the clock, not before it."""
    wave = Wave(a=1, b=idle_clock)
    wave.wait(20 * half)
    for word in words:
        for i in range(bits - 1, -1, -1):
            bit = (word >> i) & 1
            if not late_data:
                wave.set(0, bit)
                wave.wait(half)
                wave.set(1, 1 - idle_clock)
                wave.wait(half)
                wave.set(1, idle_clock)
            else:
                wave.set(1, 1 - idle_clock)
                wave.wait(half / 8)
                wave.set(0, bit)
                wave.wait(half * 7 / 8)
                wave.set(1, idle_clock)
                wave.wait(half)
        wave.wait(pause * half)
    return wave


def clocked_truth(name, idle_clock, late_data):
    rising = (idle_clock ^ late_data) == 0                           # the edge on which the data holds still
    return {"protocol": name, "clock_pin": 1, "sample": "rising" if rising else "falling"}


def spi(rng):
    mode, half = rng.randrange(4), rng.uniform(10, 600)
    words = [rng.randrange(256) for _ in range(60)]
    wave = clocked_wave(words, half, 8, mode >> 1, mode & 1, rng.choice((1, 8, 20)))
    return wave, clocked_truth("SPI mode %d" % mode, mode >> 1, mode & 1), half


def made_up_clocked(rng):
    idle_clock, late = rng.randrange(2), rng.randrange(2)
    bits, half = rng.choice((12, 16, 20, 24)), rng.uniform(10, 600)
    words = [rng.randrange(1 << bits) for _ in range(30)]
    mode = idle_clock * 2 + late
    wave = clocked_wave(words, half, bits, idle_clock, late, rng.choice((8, 20)))
    return wave, clocked_truth("SPI mode %d" % mode, idle_clock, late), half  # indistinguishable from SPI by timing


def i2c(rng, repeated=False):
    quarter = CLOCK / rng.choice((100000, 400000)) / 4
    scl = rng.randrange(2)
    sda = 1 - scl
    wave = Wave()
    wave.wait(80 * quarter)
    for _ in range(30):
        wave.set(sda, 0)                                             # START
        wave.wait(quarter)
        wave.set(scl, 0)
        first = rng.randint(1, 2) if repeated else 0                 # bytes before a repeated START
        for i, value in enumerate([rng.randrange(256) for _ in range(rng.randint(1, 5) + first)]):
            if repeated and i == first:
                wave.wait(quarter)
                wave.set(sda, 1)
                wave.wait(quarter)
                wave.set(scl, 1)
                wave.wait(quarter)
                wave.set(sda, 0)
                wave.wait(quarter)
                wave.set(scl, 0)
            for bit in [(value >> i) & 1 for i in range(7, -1, -1)] + [rng.randrange(8) == 0]:
                wave.wait(quarter)
                wave.set(sda, int(bit))
                wave.wait(quarter)
                wave.set(scl, 1)
                wave.wait(2 * quarter)
                wave.set(scl, 0)
        wave.wait(quarter)
        wave.set(sda, 0)
        wave.wait(quarter)
        wave.set(scl, 1)
        wave.wait(quarter)
        wave.set(sda, 1)                                             # STOP
        wave.wait(20 * quarter)
    return wave, {"protocol": "I2C", "clock_pin": scl, "sample": "rising", "frame_bits": 9}, quarter * 2


def can(rng, rate=None):
    rate = rate or rng.choice((125000, 250000, 500000))
    bit = CLOCK / rate * rng.uniform(0.99, 1.01)
    wave = Wave()
    wave.wait(20 * bit)
    for _ in range(20):
        data = [rng.randrange(256) for _ in range(rng.randint(0, 8))]
        _, wire = can_frame.frame(rng.randrange(0x7F0), data)
        for level in wire + [1, 0, 1] + [1] * rng.choice((10, 10, 30)):
            wave.set(0, level)
            wave.wait(bit)
    return wave, {"protocol": "CAN", "bit": bit}, bit


def one_wire(rng):
    wave = Wave()
    wave.wait(1000 * US)

    def low(width, high):
        wave.set(0, 0)
        wave.wait(width * US)
        wave.set(0, 1)
        wave.wait(high * US)
    for _ in range(3):
        low(rng.uniform(480, 640), rng.uniform(15, 60))              # reset
        low(rng.uniform(60, 240), rng.uniform(200, 400))             # presence
        for _ in range(rng.randint(16, 40)):
            low(*((rng.uniform(1, 15), 65) if rng.randrange(2) else (rng.uniform(60, 90), 10)))
    return wave, {"protocol": "1-Wire"}, 6 * US


def nec(rng):
    wave = Wave()
    wave.wait(1000 * US)
    scale = rng.uniform(0.95, 1.05)

    def mark(width, space):
        wave.set(0, 0)
        wave.wait(width * US * scale)
        wave.set(0, 1)
        wave.wait(space * US * scale)
    for _ in range(2):
        mark(9000, 4500)
        for _ in range(32):
            mark(562, 1687 if rng.randrange(2) else 562)
        mark(562, 40000)
    return wave, {"protocol": "NEC infrared"}, 562 * US


def noise(rng):
    wave = Wave()
    scale = 10 ** rng.uniform(1.3, 3.5)
    for _ in range(700):
        wave.wait(rng.expovariate(1 / scale) + 2)
        pin = rng.choice((0, 0, 0, 1))
        wave.set(pin, 1 - wave.now[pin])
    return wave, {"protocol": None}, scale


def manchester(rng):
    """A 1 is low then high. Each frame starts with a 1, as DALI's do."""
    half = rng.uniform(40, 2000)
    wave = Wave()
    wave.wait(20 * half)
    for _ in range(60):
        for bit in [1] + [rng.randrange(2) for _ in range(rng.choice((8, 16, 24)))]:
            for level in (1 - bit, bit):
                wave.set(0, level)
                wave.wait(half)
        wave.set(0, 1)
        wave.wait(rng.choice((6, 20)) * half)
    return wave, {"protocol": "Manchester"}, half


def ps2(rng):
    half = CLOCK / rng.uniform(10000, 16700) / 2
    clock = rng.randrange(2)
    wave = Wave()
    wave.wait(20 * half)
    for _ in range(40):
        bits = [rng.randrange(2) for _ in range(8)]
        for bit in [0] + bits + [1 - sum(bits) % 2, 1]:
            wave.set(1 - clock, bit)
            wave.wait(half * 0.4)
            wave.set(clock, 0)
            wave.wait(half)
            wave.set(clock, 1)
            wave.wait(half * 0.6)
        wave.wait(rng.choice((6, 20, 60)) * half)
    return wave, {"protocol": "PS/2"}, half


def ws2812(rng):
    short, long, period = rng.choice(((0.35, 0.8, 1.25), (0.4, 0.8, 1.25), (0.3, 0.6, 1.2), (0.4, 0.85, 1.25)))
    wave = Wave(a=0, b=rng.randrange(2))
    wave.wait(100 * US)
    for _ in range(12):
        for _ in range(24 * rng.randint(3, 12)):
            high = long if rng.random() < 0.4 else short
            wave.set(0, 1)
            wave.wait(high * US)
            wave.set(0, 0)
            wave.wait((period - high) * US)
        wave.wait(rng.uniform(80, 400) * US)
    return wave, {"protocol": "WS2812"}, 0.1 * US


def usb(rng):
    """Low-speed packets with random contents, and keep-alives. The two wires change within a clock of each other."""
    bit = CLOCK / 1500000 * rng.uniform(0.99, 1.01)
    minus = rng.randrange(2)
    wave = Wave(a=1 - minus, b=minus)
    wave.wait(50 * bit)

    def state(level_minus, level_plus):
        for pin in rng.sample((minus, 1 - minus), 2):
            wave.set(pin, level_minus if pin == minus else level_plus)
            wave.wait(1)
        wave.wait(bit - 2)

    def end():
        state(0, 0)
        state(0, 0)
        state(1, 0)
    for _ in range(40):
        if rng.random() < 0.3:
            end()
            wave.wait(1000 * US)
            continue
        level, ones = 1, 0
        pid = rng.choice((1, 9, 3, 11, 2, 13))
        for value in [0x80, pid | (~pid & 15) << 4] + [rng.randrange(256) for _ in range(rng.choice((0, 2, 2, 5, 10)))]:
            for i in range(8):
                ones = ones + 1 if value >> i & 1 else 0
                level ^= not ones
                state(level, 1 - level)
                if ones == 6:
                    level, ones = 1 - level, 0
                    state(level, 1 - level)
        end()
        wave.wait(rng.choice((3, 10, 200)) * bit)
    return wave, {"protocol": "USB low-speed"}, bit


def midi(rng):
    bit = CLOCK / 31250 * rng.uniform(0.99, 1.01)
    words, gaps = [], []
    for _ in range(60):
        words += [0x90 | rng.randrange(16), rng.randrange(128), rng.randrange(128)]
        gaps += [0, 0, rng.choice((0, 20, 100))]
    wave = async_wave(words, bit, 8, gap=iter(gaps).__next__)
    return wave, {"protocol": "MIDI", "frame_length": 10, "idle": 1, "bit": bit}, bit


def after_break(wave, bit, words, low, high, stop, gap):
    """A break of `low` bits, `high` bits of idle level, then 8-bit words with `stop` stop bits."""
    for level, bits in ((0, low), (1, high)):
        wave.set(0, level)
        wave.wait(bits * bit)
    for word in words:
        for level in [0] + [(word >> i) & 1 for i in range(8)] + [1] * stop:
            wave.set(0, level)
            wave.wait(bit)
        wave.wait(gap() * bit)


def lin(rng):
    bit = CLOCK / rng.choice((9600, 19200)) * rng.uniform(0.99, 1.01)
    wave = Wave()
    wave.wait(30 * bit)
    for _ in range(25):
        words = [0x55] + [rng.randrange(256) for _ in range(rng.choice((2, 4, 8)) + 2)]
        after_break(wave, bit, words, rng.randint(13, 16), rng.randint(1, 2), 1, lambda: rng.choice((0, 0, 1)))
        wave.wait(rng.choice((15, 40, 90)) * bit)
    return wave, {"protocol": "LIN", "frame_length": 10, "idle": 1, "bit": bit}, bit


def dmx(rng):
    bit = CLOCK / 250000 * rng.uniform(0.99, 1.01)
    wave = Wave()
    wave.wait(30 * bit)
    for _ in range(3):
        words = [0] + [rng.choice((0, 255, rng.randrange(256))) for _ in range(rng.choice((24, 128, 200)))]
        after_break(wave, bit, words, rng.uniform(23, 45), rng.uniform(2, 5), 2, lambda: 0)
        wave.wait(rng.choice((0, 0, 30)) * bit)
    return wave, {"protocol": "DMX512", "frame_length": 10, "idle": 1, "bit": bit}, bit


TRAFFIC = {
    "UART 8N1": uart,
    "UART 7E1": lambda rng: uart(rng, 7, True),
    "UART 8E1": lambda rng: uart(rng, 8, True),
    "made-up asynchronous": made_up_async,
    "SPI": spi,
    "made-up clocked": made_up_clocked,
    "I2C": i2c,
    "CAN": can,
    "1-Wire": one_wire,
    "NEC infrared": nec,
    "PS/2": ps2,
    "WS2812": ws2812,
    "USB low-speed": usb,
    "Manchester": manchester,
    "MIDI": midi,
    "LIN": lin,
    "DMX512": dmx,
    "noise": noise,
}


# ---------------------------------------------------------------- conditions

CONDITIONS = {
    "clean": {},
    "jitter 5 %": {"jitter": 0.05},
    "jitter 15 %": {"jitter": 0.15},
    "start mid-message": {"skip": True},
    "spikes 1-3 clocks": {"spikes": (1, 3)},
    "spikes 6-60 clocks": {"spikes": (6, 60)},
    "short: 24 edges": {"edges": 24},
    "short: 60 edges": {"edges": 60},
    "short: 150 edges": {"edges": 150},
    "never pauses": {"repeat": 8},           # the device sends the same traffic over and over, 1 ms apart
}


def make_case(kind, condition, seed):
    rng = random.Random("%s|%s|%d" % (kind, condition, seed))
    options = CONDITIONS[condition]
    wave, truth, unit = TRAFFIC[kind](rng)
    runs = runs_of(wave, rng, jitter=options.get("jitter", 0.0) * unit,
                   skip=rng.randrange(1, 120) if options.get("skip") else 0,
                   edges=whole_messages(wave, options["edges"], unit) if "edges" in options else None)
    if "spikes" in options:
        runs = add_spikes(runs, rng, *options["spikes"], every=25)
    if "repeat" in options:
        runs = [list(r) for _ in range(options["repeat"]) for r in runs[:-1] + [runs[-1][:2] + [1000 * US]]]
    return runs, truth                      # as on the pins: detect() filters them


NOTHING = {"protocol": "unknown", "matched": False, "known": False, "program": None, "parameters": {}}


# clocks from the end of one attempt to the start of the next: the rates, the signatures, the choice, the clear
DECIDING = len(autodetect.RATE_WINDOWS) + len(autodetect.SIGNATURES) + 4


def attempt(runs):
    """One attempt on filtered runs: (result, clocks listened to)."""
    detector = autodetect.Detector(CLOCK, levels=(runs[0][0], runs[0][1]))
    used = 0
    for a, b, n in runs:
        # the chip decides within a long silence and listens again in the rest of it: do not take that as one piece
        for part in (min(n, autodetect.SAT + 1), max(n - autodetect.SAT - 1, 0)):
            if part and not detector.done:
                detector.segment(a, b, part)
                used = detector.clocks
        if detector.done:
            break
    if not detector.done:                   # the traffic ran out first: the chip is still listening
        return dict(NOTHING, parameters={}), used
    return detector.result(), used + DECIDING


def skip(runs, clocks):
    """What is left of `runs` after `clocks`."""
    out = []
    for a, b, n in runs:
        if clocks < n:
            out.append([a, b, n - clocks])
        clocks = max(0, clocks - n)
    return out


ATTEMPTS = 12                               # the chip never stops trying; the test waves are used up before this


def wait_for_idle(runs, result):
    """The receiver is enabled once the wires have rested: what is left of the (filtered) runs then, and the clocks used."""
    p, quiet, used = result["parameters"], 0, 0
    clocked = "clock_pin" in p
    needed = 4 * p["half_period"] if clocked else 10 * p["unit"]
    data = None
    for i, run in enumerate(runs):
        if clocked:
            rests = run[p["clock_pin"]] == p["idle_clock"]
            quiet = quiet if data == run[p["data_pin"]] else 0
            data = run[p["data_pin"]]
        else:
            rests = run[0] == p["idle"]
        if rests and quiet + run[2] >= needed:
            left = run[2] - (needed - quiet)
            return [[run[0], run[1], left]] + runs[i + 1:], used + needed - quiet
        quiet = quiet + run[2] if rests else 0
        used += run[2]
    return [], used


def check(runs, result):
    """Load the receiver and judge what follows: (known at the end, known at any time, failed, clocks used, break seen)."""
    runs, used = wait_for_idle(runs, result)
    if not runs:
        return False, False, False, used, False
    checker, ever = autodetect.Checker(result, runs[0][:2]), False
    for a, b, n in runs:
        checker.segment(a, b, n)
        used += n
        ever |= checker.known
        if checker.failed:
            return False, ever, True, used, checker.break_seen
    return checker.known, ever, False, used, checker.break_seen


def detect(runs, filters=(autodetect.FILTER_CLOCKS, autodetect.SLOW_FILTER_CLOCKS) * (ATTEMPTS // 2)):
    """Like the chip: an attempt that ends in "unknown", or whose receiver fails the check, is followed by one with the
    other filter, on what comes next. The result's `claims` are all answers that were called known at some moment."""
    claims = []
    for filter_clocks in filters:
        filtered = autodetect.deglitch(runs, filter_clocks)
        result, used = attempt(filtered)
        if result["matched"] and not result["program"]:
            break                                                    # named only: it goes on listening
        if result["program"]:
            known, ever, failed, more, broke = check(skip(filtered, used), result)
            if ever:
                claims.append(dict(result, known=True))
            if not failed:
                result = {**result, "known": known, "break": result["break"] or broke}
                break
            used += more
            result = dict(NOTHING, parameters={})
        runs = skip(runs, used)
        if not runs:
            break
    return dict(result, claims=claims)


def settings_fit(result, truth):
    """Would the loaded receiver, with these settings, read this traffic?"""
    p, program = result["parameters"], str(result["program"])
    if program.startswith("clocked_rx"):
        return (p["clock_pin"], p["sample"]) == (truth.get("clock_pin"), truth.get("sample")) and \
            ("frame_bits" not in truth or p["frame_bits"] == truth["frame_bits"])
    if "bit" not in truth or abs(8 * p["period"] / truth["bit"] - 1) > 0.04:
        return False
    if program == "uart_rx_parity":
        return (p["frame_length"], p["parity"]) == (truth.get("frame_length"), 0)
    return program != "uart_rx" or (p["frame_length"], p["idle"]) == (truth.get("frame_length"), truth.get("idle"))


def score(result, truth):
    if any(score_one(claim, truth) == "LIE" for claim in result.get("claims", ())):
        return "LIE"
    return score_one(result, truth)


def score_one(result, truth):
    name, program = truth["protocol"], result["program"]
    if not result["matched"] and not program:
        return "right" if name is None else "unknown"
    wrong = "LIE" if result["known"] else "guess"
    if name is None:
        return wrong
    if name in ("MIDI", "LIN", "DMX512"):                            # a UART for the chip; the host may name it from the rate
        name = "UART"
    named_right = result["protocol"] == name or (not result["matched"] and name.startswith("SPI") and result["protocol"] == "clocked")
    if name == "UART" and result["protocol"] == "asynchronous":      # right settings, honestly not claimed as UART
        named_right = True
    if not named_right:
        return wrong
    if program:
        return "right" if settings_fit(result, truth) else wrong
    return "right" if name in NAMED_ONLY else "unknown"              # named, too fast to receive


NAMED_ONLY = [s["name"] for s in autodetect.SIGNATURES if not s["program"]]
OUTCOMES = ("right", "unknown", "guess", "LIE")


def one_cell(job):
    kind, condition, seeds = job
    return (kind, condition), collections.Counter(
        score(detect(runs), truth) for runs, truth in
        (make_case(kind, condition, seed) for seed in seeds))


def measure(cases=100, first_seed=0):
    """{(traffic, condition): Counter of outcomes}."""
    jobs = [(kind, condition, range(first_seed, first_seed + cases)) for condition in CONDITIONS for kind in TRAFFIC]
    with multiprocessing.Pool() as pool:
        return dict(pool.map(one_cell, jobs, chunksize=1))


def report(table, key, names):
    print("%-22s %7s %8s %6s %5s   (%%)" % ("", *OUTCOMES))
    for name in names:
        total = collections.Counter()
        for cell, counter in table.items():
            if cell[key] == name:
                total.update(counter)
        n = sum(total.values())
        print("%-22s %7.1f %8.1f %6.1f %5.1f" % (name, *(100 * total[o] / n for o in OUTCOMES)))


if __name__ == "__main__":
    numbers = [int(a) for a in sys.argv[1:] if a.isdigit()]
    result = measure(*numbers)
    print("by condition")
    report(result, 1, CONDITIONS)
    print("\nby traffic")
    report(result, 0, TRAFFIC)
    total = collections.Counter()
    for counter in result.values():
        total.update(counter)
    print("\nall:", {o: total[o] for o in OUTCOMES}, "of", sum(total.values()))
    if "--detail" in sys.argv:
        for (kind, condition), counter in result.items():
            if counter["guess"] or counter["LIE"] or counter["unknown"] > sum(counter.values()) / 5:
                print("  %-22s %-20s %s" % (kind, condition, dict(counter)))
