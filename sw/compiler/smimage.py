#!/usr/bin/env python3
"""Turn a .sm program into an upload image for the chip (runs on the PC).

    python sw/compiler/smimage.py programs/uart_tx.sm uart_tx.json pin_line=P11 bit_rate=115200

The image is a JSON file with the table words and the engine settings; sw/host/protoemu.py uploads it.
Settings are `key=value`, given on the command line or in the program as `config key=value ...` lines outside the
state blocks (smc.py ignores those). The command line wins. The shipped programs have presets (presets.py) for
everything except the pins. A setting that neither gives keeps the chip's reset value.

    bit_rate          bits per second (instead of period)
    ticks_per_bit     needed with bit_rate for a program of your own
    clock             chip clock in Hz, default 60000000
    engine            0 or 1: the engine the image is meant for

    period            chip clocks per tick, 0..65535 (0 or 1: every clock); may end in .5 (7.5: 7 and 8 in turn)
    stuffing, nrzi, open_drain, resync                        0 or 1
    pin_line, pin_sck, pin_cs                                 P5..P18 or none
    pin_in, pin_in2                                           P0..P18 or none
    pin_select                                                P0..P18 or none (the engine rests while it is high)
    irq_level         received bytes that raise IRQ, 0..8 (0: never)
    pulse_long, pulse_timeout  0..255 ticks (pulse timer)     pulse_rx  0 or 1 (sample pulse widths)
    match, mask       0..255: condition rx_match = received byte equals match in the bits set in mask (reset 0, 0xFF)
    stuff_limit       0..15          stuff_only_ones          0 or 1
    crc_width         1..16          crc_poly, crc_init, crc_residue  0..0xFFFF          crc_invert  0 or 1
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import smc  # noqa: E402
from presets import PRESETS  # noqa: E402

ABITS = 5                      # the chip has 32 states per engine (src/project.v)
WORD_BYTES = 7                 # a table word is staged in 7 bytes, TBL_B0..TBL_B6 (src/host_regs.v)
NO_PIN = 31

RANGES = {
    "period": (0, 0xFFFF),
    "stuffing": (0, 1), "nrzi": (0, 1), "open_drain": (0, 1), "resync": (0, 1),
    "irq_level": (0, 8),
    "pulse_long": (0, 255), "pulse_timeout": (0, 255), "pulse_rx": (0, 1),
    "match": (0, 255), "mask": (0, 255),
    "stuff_limit": (0, 15), "stuff_only_ones": (0, 1),
    "crc_width": (1, 16), "crc_poly": (0, 0xFFFF), "crc_init": (0, 0xFFFF), "crc_residue": (0, 0xFFFF),
    "crc_invert": (0, 1),
    "bit_rate": (1, 30000000), "ticks_per_bit": (1, 100000), "clock": (1, 66000000), "engine": (0, 1),
}
DEFAULT_CLOCK = 60000000                 # info.yaml
MAX_RATE_ERROR = 0.02                    # for protocols without a clock wire
# the lowest usable pin of each signal: P0..P4 are inputs only (src/pin_matrix.v)
PINS = {"pin_line": 5, "pin_sck": 5, "pin_cs": 5, "pin_in": 0, "pin_in2": 0, "pin_select": 0}


def parse_setting(item):
    """'pin_line=P11' -> ('pin_line', 11)."""
    key, sep, text = item.partition("=")
    if not sep:
        raise smc.CompileError("setting '%s' is not key=value" % item)
    if key in PINS:
        if text.lower() == "none":
            return key, NO_PIN
        m = re.fullmatch(r"[Pp](\d+)", text)
        if not m or not PINS[key] <= int(m.group(1)) <= 18:
            raise smc.CompileError("%s must be P%d..P18 or none, not '%s'" % (key, PINS[key], text))
        return key, int(m.group(1))
    if key not in RANGES:
        raise smc.CompileError("unknown setting '%s'" % key)
    low, high = RANGES[key]
    try:
        value = int(text, 0) if key != "period" or not text.endswith(".5") else float(text)
    except ValueError:
        raise smc.CompileError("%s: '%s' is not a number" % (key, text))
    if not low <= value <= high:
        raise smc.CompileError("%s must be %d..%d, not %s" % (key, low, high, value))
    return key, value


def outside_states(text):
    """Read the lines outside the state blocks: returns (program name or None, settings).

    smc.py skips anything it does not recognise there; here it is an error, so that a typo is not silently ignored.
    """
    rest = re.sub(r"state\s+\w+\s*\{.*?\}", "", re.sub(r"#.*", "", text), flags=re.S)
    name, settings = None, {}
    for line in rest.splitlines():
        words = line.split()
        if not words:
            continue
        if words[0] == "program" and len(words) == 2:
            name = words[1]
        elif words[0] == "config" and len(words) > 1:
            settings.update(parse_setting(w) for w in words[1:])
        else:
            raise smc.CompileError("cannot parse '%s' outside a state" % line.strip())
    return name, settings


def speed(rate, clock, ticks, master):
    """The tick period for a bit rate, and the rate it really gives."""
    exact = clock / (rate * ticks)
    # a chip that generates the clock may always be slower, so round its period up; otherwise round to the nearest
    period = -(-clock // (rate * ticks)) if master else int(2 * exact + 0.499) / 2
    period = int(period) if period == int(period) else period        # half clocks if they come closer
    if not 1 <= period <= 0xFFFF:
        raise smc.CompileError("%d bit/s is out of reach: %d to %d with this program and a %d Hz clock"
                               % (rate, clock // (0xFFFF * ticks) + 1, clock // ticks, clock))
    actual = clock / (period * ticks)
    if not master and abs(actual - rate) > MAX_RATE_ERROR * rate:
        raise smc.CompileError("%d bit/s is not possible: the nearest is %d bit/s" % (rate, actual))
    return period, int(actual + 0.5)


def check_pins(settings, preset):
    """Fill in the pins that default to another one, and reject pin choices that cannot work."""
    if preset:
        for key, label in preset["pins"].items():
            if key != "pin_select" and settings.get(key, NO_PIN) == NO_PIN:      # a chip select may be left out
                raise smc.CompileError("choose a pin for %s (%s=P..)" % (label, key))
        for key, other in preset["same"].items():
            settings.setdefault(key, settings[other])
    driven = [settings[k] for k in ("pin_line", "pin_sck", "pin_cs") if settings.get(k, NO_PIN) != NO_PIN]
    if len(driven) != len(set(driven)):
        raise smc.CompileError("two outputs use the same pin")
    if settings.get("open_drain"):
        for key in ("pin_line", "pin_sck"):
            if settings.get(key, NO_PIN) < 11:
                raise smc.CompileError("open drain only works on P11..P18, so %s cannot be P%d" % (key, settings[key]))


def build(text, overrides=(), presets=True):
    """Compile program text into an image (a dict). `overrides` are 'key=value' strings. Raises smc.CompileError."""
    name, given = outside_states(text)
    given.update(parse_setting(item) for item in overrides)
    preset = PRESETS.get(name) if presets else None
    settings = dict(preset["settings"]) if preset else {}
    settings.update(given)

    # these describe the build, not a register
    engine = settings.pop("engine", preset["engine"] if preset else 0)
    clock = settings.pop("clock", DEFAULT_CLOCK)
    rate = settings.pop("bit_rate", None)
    ticks = settings.pop("ticks_per_bit", preset["ticks"] if preset else None)
    if rate and "period" in given:
        raise smc.CompileError("give either bit_rate or period, not both")
    if rate is None and preset and "period" not in settings:
        rate = preset["rate"]
    if rate:
        if not ticks:
            raise smc.CompileError("bit_rate needs ticks_per_bit (how many ticks the program spends on one bit)")
        settings["period"], rate = speed(rate, clock, ticks, preset["master"] if preset else False)
    elif ticks and settings.get("period"):
        rate = int(clock / (settings["period"] * ticks) + 0.5)
    check_pins(settings, preset)

    order, states = smc.parse(text)
    if not order:
        raise smc.CompileError("the program has no states")
    if len(order) > 1 << ABITS:
        raise smc.CompileError("%d states, but an engine holds %d" % (len(order), 1 << ABITS))
    errors = smc.check(order, states)
    if errors:
        raise smc.CompileError("; ".join(errors))
    _, words = smc.encode(order, states, ABITS)
    table = [[(word >> (8 * i)) & 0xFF for i in range(WORD_BYTES)] for word in words]
    return {"name": name, "states": order, "table": table, "settings": settings,
            "engine": engine, "clock": clock, "bit_rate": rate, "warnings": smc.reset_warnings(order, states)}


def main(argv):
    if len(argv) < 3:
        print("usage: smimage.py program.sm image.json [key=value ...]", file=sys.stderr)
        return 2
    try:
        with open(argv[1], encoding="utf-8") as f:
            image = build(f.read(), argv[3:])
    except smc.CompileError as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    for warning in image["warnings"]:
        print("warning: " + warning, file=sys.stderr)
    with open(argv[2], "w", encoding="utf-8") as f:
        json.dump(image, f)
    rate = ", %d bit/s" % image["bit_rate"] if image["bit_rate"] else ""
    print("ok: %d states, engine %d%s -> %s" % (len(image["states"]), image["engine"], rate, argv[2]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
