#!/usr/bin/env python3
"""Turn a .sm program into an upload image for the chip (runs on the PC).

    python sw/compiler/smimage.py programs/uart_tx.sm uart_tx.json pin_line=P11 period=65

The image is a JSON file with the table words and the engine settings; sw/host/protoemu.py uploads it.
Settings are `key=value`, given on the command line or in the program as `config key=value ...` lines outside the
state blocks (smc.py ignores those). The command line wins. A setting that is not given keeps the chip's reset value.

    period            chip clocks per tick, 0..65535 (0 or 1: every clock)
    stuffing, nrzi, open_drain, resync                        0 or 1
    pin_line, pin_sck, pin_cs                                 P5..P18 or none
    pin_in, pin_in2                                           P0..P18 or none
    irq_level         received bytes that raise IRQ, 0..8 (0: never)
    stuff_limit       0..15          stuff_only_ones          0 or 1
    crc_width         1..16          crc_poly, crc_init, crc_residue  0..0xFFFF          crc_invert  0 or 1
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import smc  # noqa: E402

ABITS = 5                      # the chip has 32 states per engine (src/project.v)
WORD_BYTES = 7                 # a table word is staged in 7 bytes, TBL_B0..TBL_B6 (src/host_regs.v)
NO_PIN = 31

RANGES = {
    "period": (0, 0xFFFF),
    "stuffing": (0, 1), "nrzi": (0, 1), "open_drain": (0, 1), "resync": (0, 1),
    "irq_level": (0, 8),
    "stuff_limit": (0, 15), "stuff_only_ones": (0, 1),
    "crc_width": (1, 16), "crc_poly": (0, 0xFFFF), "crc_init": (0, 0xFFFF), "crc_residue": (0, 0xFFFF),
    "crc_invert": (0, 1),
}
# the lowest usable pin of each signal: P0..P4 are inputs only (src/pin_matrix.v)
PINS = {"pin_line": 5, "pin_sck": 5, "pin_cs": 5, "pin_in": 0, "pin_in2": 0}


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
        value = int(text, 0)
    except ValueError:
        raise smc.CompileError("%s: '%s' is not a number" % (key, text))
    if not low <= value <= high:
        raise smc.CompileError("%s must be %d..%d, not %d" % (key, low, high, value))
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


def build(text, overrides=()):
    """Compile program text into an image (a dict). `overrides` are 'key=value' strings. Raises smc.CompileError."""
    name, settings = outside_states(text)
    settings.update(parse_setting(item) for item in overrides)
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
    return {"name": name, "states": order, "table": table, "settings": settings}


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
    with open(argv[2], "w", encoding="utf-8") as f:
        json.dump(image, f)
    print("ok: %d states, settings %s -> %s" % (len(image["states"]), image["settings"], argv[2]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
