#!/usr/bin/env python3
"""A second round of stress for the detector model: traffic and conditions that stress.py does not have, most of them
chosen to provoke a confident wrong answer.

    python sw/model/stress_extra.py [cases per traffic and condition, default 100] [first seed, default 0] [--detail]

Same scores as stress.py. "nothing" below means that no receiver on the chip fits, so any answer is wrong.
"""
import collections
import multiprocessing
import random
import sys

import stress
from stress import CLOCK, US, Wave

NOTHING = {"protocol": None}          # no name fits it


def ws2812(rng):
    wave, t = Wave(a=0), CLOCK / 800000
    wave.wait(400 * t)
    for _ in range(20):
        for _ in range(24 * rng.randint(2, 8)):
            high = 0.64 if rng.randrange(2) else 0.32
            wave.set(0, 1)
            wave.wait(high * t)
            wave.set(0, 0)
            wave.wait((1 - high) * t)
        wave.wait(rng.uniform(60, 300) * US)
    return wave, {"protocol": "WS2812"}, t / 3


def pwm(rng):
    """A servo or LED dimmer: a fixed period, a width that drifts."""
    period = 10 ** rng.uniform(3, 5.5)
    wave, duty = Wave(), rng.uniform(0.05, 0.95)
    wave.wait(period)
    for _ in range(400):
        duty = min(0.95, max(0.05, duty + rng.uniform(-0.03, 0.03)))
        wave.set(0, 0)
        wave.wait((1 - duty) * period)
        wave.set(0, 1)
        wave.wait(duty * period)
    return wave, NOTHING, period / 10


def pulse_distance(rng):
    unit = rng.uniform(100, 3000)
    wave = Wave()
    wave.wait(50 * unit)
    for _ in range(10):
        for _ in range(32):
            wave.set(0, 0)
            wave.wait(unit)
            wave.set(0, 1)
            wave.wait(unit * rng.choice((1, 3)))
        wave.wait(40 * unit)
    return wave, NOTHING, unit


def square_clock(rng):
    """A clock on b and nothing on a."""
    half = rng.uniform(10, 2000)
    wave = Wave()
    wave.wait(20 * half)
    for _ in range(600):
        wave.wait(half)
        wave.set(1, 1 - wave.now[1])
    return wave, NOTHING, half


def quadrature(rng):
    """An encoder turning, sometimes reversing: two square waves a quarter apart."""
    quarter = rng.uniform(20, 3000)
    wave, step, direction = Wave(a=0, b=0), 0, 1
    wave.wait(20 * quarter)
    for _ in range(700):
        if rng.randrange(150) == 0:
            direction = -direction
        step += direction
        wave.wait(quarter * rng.uniform(0.95, 1.05))
        wave.set(0, ((step + 1) >> 1) & 1)
        wave.set(1, (step >> 1) & 1)
    return wave, NOTHING, quarter * 2


def differential(rng):
    """A UART on a and its inverse on b (RS-485 seen on both wires)."""
    wave, truth, unit = stress.uart(rng)
    both = Wave(a=1, b=0)
    for when, _, level in wave.changes:
        both.t = when
        both.set(0, level)
        both.set(1, 1 - level)
    return both, truth, unit


def full_duplex(rng):
    """Two unrelated UARTs; the answer should describe the one on a."""
    wave, truth, unit = stress.uart(rng)
    other, _, _ = stress.uart(rng)
    merged = Wave()
    for when, pin, level in sorted(wave.changes + [(t, 1, v) for t, _, v in other.changes]):
        merged.t = when
        merged.set(pin, level)
    return merged, truth, unit


def inverted_uart(rng):
    """8N1 at a standard rate with the line idle low: receivable, but not the stored UART signature."""
    bit = CLOCK / rng.choice(stress.BAUDS) * rng.uniform(0.985, 1.015)
    words = [rng.randrange(256) for _ in range(150)]
    wave = stress.async_wave(words, bit, 8, idle=0, gap=lambda: 30 if rng.random() < 0.2 else rng.choice((0, 1)))
    return wave, {"protocol": "asynchronous", "frame_length": 10, "idle": 0, "bit": bit}, bit


def two_stop_bits(rng):
    bit = CLOCK / rng.choice(stress.BAUDS)
    words = [rng.randrange(256) for _ in range(150)]
    wave = stress.async_wave(words, bit, 8, stop=2, gap=lambda: rng.choice((0, 0, 1, 20)))
    return wave, {"protocol": "UART", "frame_length": 10, "idle": 1, "bit": bit}, bit   # a 10-bit receiver reads it


def random_levels(rng):
    """Both wires change on a common grid at a standard rate, at random: looks orderly, means nothing."""
    bit = CLOCK / rng.choice(stress.BAUDS)
    wave = Wave()
    wave.wait(20 * bit)
    for _ in range(1500):
        wave.wait(bit)
        wave.set(0, rng.randrange(2))
    return wave, NOTHING, bit


def uart_1m(rng):
    bit = CLOCK / 1000000 * rng.uniform(0.985, 1.015)
    words = [rng.randrange(256) for _ in range(150)]
    wave = stress.async_wave(words, bit, 8, gap=lambda: 30 if rng.random() < 0.2 else rng.choice((0, 1)))
    return wave, {"protocol": "UART", "frame_length": 10, "idle": 1, "bit": bit}, bit


def i2c_registers(rng):
    """How most sensors are read: write the register's number, then a repeated START and the data."""
    return stress.i2c(rng, repeated=True)


TRAFFIC = {
    "UART 1 Mbit/s": uart_1m, "UART 8O1": lambda rng: stress.uart(rng, parity=1),
    "CAN 1 Mbit/s": lambda rng: stress.can(rng, 1000000), "I2C register reads": i2c_registers,
    "WS2812": ws2812, "PWM": pwm, "pulse distance": pulse_distance, "clock alone": square_clock,
    "quadrature": quadrature, "random bits, no frames": random_levels, "differential UART": differential,
    "two UARTs": full_duplex, "inverted UART": inverted_uart, "UART 8N2": two_stop_bits,
}

# conditions: (stress.py's options, plus `slow`: rising edges late by this share of a unit, `drift`: clock error)
CONDITIONS = {
    "clean": {},
    "jitter 5 % and spikes": {"jitter": 0.05, "spikes": (1, 3)},
    "slow rising edges 20 %": {"slow": 0.2},
    "slow rising edges 40 %": {"slow": 0.4},
    "sender 3 % off": {"drift": 0.03},
    "start mid-message": {"skip": True},
    "short: 60 edges": {"edges": 60},
}


def make_case(kind, condition, seed):
    rng = random.Random("x|%s|%s|%d" % (kind, condition, seed))
    options = CONDITIONS[condition]
    make = TRAFFIC.get(kind) or stress.TRAFFIC[kind]
    wave, truth, unit = make(rng)
    if "slow" in options:                                   # an open-drain wire: high comes late
        wave.changes = sorted((t + (options["slow"] * unit if level else 0), pin, level) for t, pin, level in wave.changes)
    if "drift" in options:
        factor = 1 + rng.choice((-1, 1)) * options["drift"]
        wave.changes = [(t * factor, pin, level) for t, pin, level in wave.changes]
        truth = dict(truth, bit=truth["bit"] * factor) if "bit" in truth else truth
    runs = stress.runs_of(wave, rng, jitter=options.get("jitter", 0.0) * unit,
                          skip=rng.randrange(1, 120) if options.get("skip") else 0,
                          edges=stress.whole_messages(wave, options["edges"], unit) if "edges" in options else None)
    if "spikes" in options:
        runs = stress.add_spikes(runs, rng, *options["spikes"], every=25)
    return runs, truth


def one_cell(job):
    kind, condition, seeds = job
    return (kind, condition), collections.Counter(
        stress.score(stress.detect(runs), truth) for runs, truth in (make_case(kind, condition, s) for s in seeds))


def measure(cases=100, first_seed=0):
    """{(traffic, condition): Counter of outcomes}. stress.py's own traffic is run under the new conditions too."""
    new = [c for c in CONDITIONS if c.startswith(("jitter 5 % and", "slow", "sender"))]
    jobs = [(k, c, range(first_seed, first_seed + cases)) for k in TRAFFIC for c in CONDITIONS]
    jobs += [(k, c, range(first_seed, first_seed + cases)) for k in stress.TRAFFIC for c in new]
    with multiprocessing.Pool() as pool:
        return dict(pool.map(one_cell, jobs, chunksize=1))


if __name__ == "__main__":
    numbers = [int(a) for a in sys.argv[1:] if a.isdigit()]
    result = measure(*numbers)
    for title, key, names in (("by condition", 1, CONDITIONS), ("by traffic", 0, list(TRAFFIC) + list(stress.TRAFFIC))):
        print("\n" + title)
        stress.report(result, key, names)
    total = collections.Counter()
    for counter in result.values():
        total.update(counter)
    print("\nall:", {o: total[o] for o in stress.OUTCOMES}, "of", sum(total.values()))
    if "--detail" in sys.argv:
        for (kind, condition), counter in result.items():
            if counter["guess"] or counter["LIE"]:
                print("  %-22s %-24s %s" % (kind, condition, dict(counter)))
