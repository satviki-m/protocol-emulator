#!/usr/bin/env python3
"""Recognize a known protocol from captured edges, and suggest the program and settings that go with it (PC).

    python sw/detect/detect.py capture.csv

The file is what most logic analyzers export: a header `time,<name>,<name>...`, then one row per change (or per sample)
with the time in seconds and each signal's level, 0 or 1.

Recognized: UART, CAN, 1-Wire and NEC infrared on one signal; I2C on two; SPI on two or more (clock, data, optionally
chip select). Anything else is reported as "unknown" with the measured pulse widths. Nothing is guessed: no state tables
are invented.
"""
import os
import sys
from bisect import bisect_right

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "model"))
from can_frame import crc15  # noqa: E402

STANDARD_BAUD = (300, 1200, 2400, 4800, 9600, 19200, 38400, 57600, 115200, 230400, 250000, 460800, 500000, 921600, 1000000)
CAN_RATES = (1000000, 800000, 500000, 250000, 125000, 100000, 83333, 50000, 20000, 10000)


class Signal:
    """A digital signal: its level before the first edge, and the times (in seconds) at which it toggles."""

    def __init__(self, initial, edges):
        self.initial = initial
        self.edges = list(edges)

    def level(self, t):
        return self.initial ^ (bisect_right(self.edges, t) & 1)

    def level_after(self, i):
        """The level that edge number i changes to."""
        return self.initial ^ ((i + 1) & 1)

    def pulses(self):
        """(start, width, level) of every complete pulse."""
        return [(a, b - a, self.level_after(i)) for i, (a, b) in enumerate(zip(self.edges, self.edges[1:]))]


def near(value, target, tolerance=0.2):
    return abs(value - target) <= tolerance * target


def snap(rate, standard):
    """A standard rate within 3 % of the measured one, else the measured one."""
    best = min(standard, key=lambda s: abs(s - rate))
    return best if near(rate, best, 0.03) else int(rate + 0.5)


def median(values):
    ordered = sorted(values)
    return ordered[len(ordered) // 2]


def found(protocol, program=None, pins=(), rate=None, note="", **details):
    """A result. `program` is the shipped program that goes with what was seen (None: there is none)."""
    return {"protocol": protocol, "program": program, "pins": list(pins), "bit_rate": rate, "note": note,
            "details": details}


# ---- one signal ----

def nec(signal):
    """NEC infrared, as a demodulating receiver puts it out: idle high, marks low, 562.5 us units."""
    pulses = signal.pulses()
    frames, repeats = [], 0
    for i, (_, width, level) in enumerate(pulses):
        if level != 0 or not near(width, 9000e-6) or i + 2 >= len(pulses):
            continue
        space = pulses[i + 1][1]
        if near(space, 2250e-6) and near(pulses[i + 2][1], 562e-6, 0.3):
            repeats += 1
            continue
        body = pulses[i + 2:i + 2 + 65]                       # 32 x (mark, space) and the closing mark
        if not near(space, 4500e-6) or len(body) < 65:
            continue
        marks, spaces = body[0::2], body[1:64:2]
        if not all(near(m[1], 562e-6, 0.3) for m in marks):
            continue
        if not all(near(s[1], 562e-6, 0.3) or near(s[1], 1687e-6, 0.2) for s in spaces):
            continue
        bits = [1 if s[1] > 1100e-6 else 0 for s in spaces]
        data = [sum(bit << k for k, bit in enumerate(bits[n:n + 8])) for n in range(0, 32, 8)]
        if data[2] ^ data[3] == 0xFF:                          # the command is followed by its inverse
            address = data[0] if data[0] ^ data[1] == 0xFF else data[0] | data[1] << 8
            frames.append((address, data[2]))
    if frames:
        return found("NEC infrared", frames=frames, repeats=repeats,
                     note="no shipped program receives NEC (it needs long pulse widths measured)")


def one_wire(signal):
    """1-Wire at standard speed: a reset (low >= 480 us), the presence answer, then time slots."""
    pulses = signal.pulses()
    lows = [(i, t, w) for i, (t, w, level) in enumerate(pulses) if level == 0]
    for n, (i, start, width) in enumerate(lows):
        if not 440e-6 <= width <= 960e-6 or n + 1 >= len(lows):
            continue
        _, presence_start, presence = lows[n + 1]
        if not (10e-6 <= presence_start - (start + width) <= 70e-6 and 55e-6 <= presence <= 260e-6):
            continue
        bits = []
        for _, _, w in lows[n + 2:]:
            if w >= 440e-6:                                    # the next reset
                break
            if w > 125e-6:
                return None
            bits.append(1 if w < 15e-6 else 0)
        if len(bits) >= 8:
            command = sum(bit << k for k, bit in enumerate(bits[:8]))
            return found("1-Wire", first_byte=command, slots=len(bits), note="no shipped program speaks 1-Wire")


def can_frame_at(signal, start, bit):
    """Read one CAN frame whose start-of-frame edge is at `start`. None unless the CRC matches."""
    edges = signal.edges
    position = [start, start + bit / 2]                        # [last edge used to resynchronize, next sample]
    wire = {"run": 0, "last": None}

    def raw():
        k = bisect_right(edges, position[1]) - 1
        if k >= 0 and edges[k] > position[0]:                  # resynchronize on the edge since the last sample
            position[0] = edges[k]
            position[1] = edges[k] + bit / 2
        level = signal.level(position[1])
        position[1] += bit
        return level

    def take(count):
        out = []
        while len(out) < count:
            level = raw()
            if wire["run"] == 5:                               # this must be a stuff bit
                if level == wire["last"]:
                    raise ValueError
                wire["last"], wire["run"] = level, 1
                continue
            wire["run"] = wire["run"] + 1 if level == wire["last"] else 1
            wire["last"] = level
            out.append(level)
        return out

    def number(bits):
        return int("".join(str(b) for b in bits), 2)

    try:
        bits = take(14)                                        # SOF, ID[10:0], RTR, IDE
        identifier, remote, extended = number(bits[1:12]), bits[12], bits[13]
        if extended:
            bits += take(18 + 3)                               # ID[17:0], RTR, r1, r0
            identifier, remote = identifier << 18 | number(bits[14:32]), bits[32]
        else:
            bits += take(1)                                    # r0
        dlc_bits = take(4)
        bits += dlc_bits
        length = 0 if remote else min(number(dlc_bits), 8)
        data = take(8 * length)
        bits += data
        if number(take(15)) != crc15(bits):
            return None
    except ValueError:
        return None
    payload = [number(data[i:i + 8]) for i in range(0, len(data), 8)]
    return {"id": identifier, "extended": bool(extended), "data": payload, "end": position[1]}


def can(signal):
    best = None
    falling = [t for i, t in enumerate(signal.edges) if signal.level_after(i) == 0]
    for rate in CAN_RATES:
        bit = 1.0 / rate
        frames, busy_until, previous_rise = [], 0.0, None
        for i, t in enumerate(signal.edges):
            if signal.level_after(i) == 1:
                previous_rise = t
                continue
            # a start of frame follows at least 7 recessive bits
            if t < busy_until or (previous_rise is not None and t - previous_rise < 6.5 * bit):
                continue
            frame = can_frame_at(signal, t, bit)
            if frame:
                frames.append(frame)
                busy_until = frame["end"]
        if frames and (best is None or len(frames) > len(best[1])):
            best = (rate, frames)
    if best and falling:
        rate, frames = best
        extended = any(f["extended"] for f in frames)
        return found("CAN", None if extended else "can_frame_rx_var", [] if extended else ["pin_in"], rate,
                     note="extended identifiers: the shipped receivers handle standard frames only" if extended else
                     "the program listens; it does not acknowledge",
                     frames=[(f["id"], f["data"]) for f in frames])


def uart_frames(signal, bit, data_bits, parity):
    """Decode every frame; None as soon as one does not fit (stop bit, parity, or an edge off the bit grid)."""
    length = 1 + data_bits + (parity is not None) + 1
    frames, i = [], 0
    while i < len(signal.edges):
        start = signal.edges[i]
        if signal.level_after(i) != 0:
            return None
        if start + (length - 0.5) * bit > signal.edges[-1] + (length + 1) * bit:
            break
        bits = [signal.level(start + (k + 0.5) * bit) for k in range(length)]
        if bits[0] != 0 or bits[-1] != 1:
            return None
        value = sum(b << k for k, b in enumerate(bits[1:1 + data_bits]))
        if parity is not None and (sum(bits[1:2 + data_bits]) & 1) != parity:
            return None
        end = start + (length - 0.5) * bit
        while i < len(signal.edges) and signal.edges[i] < end:
            grid = (signal.edges[i] - start) / bit
            if abs(grid - round(grid)) > 0.3:
                return None
            i += 1
        frames.append((start, value))
    return frames


def uart(signal):
    """UART with an idle-high line. Needs a few bytes; the data must contain some single-bit pulses."""
    if signal.initial != 1 or len(signal.edges) < 6:
        return None
    widths = [w for _, w, _ in signal.pulses()]
    if max(widths) <= 1.25 * min(widths):
        return None                                            # a plain square wave is a clock, not data
    shortest = median([w for w in widths if w <= 1.5 * min(widths)])
    # Low pulses are always inside a frame, so a whole number of bits; a high pulse may include a pause of any length.
    lows = [w for _, w, level in signal.pulses() if level == 0]
    for divide in (1, 2, 3):                                   # the shortest pulse may be 2 or 3 bits long
        bit = shortest / divide
        counts = [(w, round(w / bit)) for w in lows if w < 10.5 * bit]
        if not counts or not sum(n for _, n in counts):
            continue
        bit = sum(w for w, _ in counts) / sum(n for _, n in counts)
        fits = {}
        for data_bits, parity in ((8, None), (8, 0), (8, 1), (7, 0), (7, 1), (7, None)):
            frames = uart_frames(signal, bit, data_bits, parity)
            if frames and len(frames) >= 3:
                fits[data_bits, parity] = frames
        if fits:
            return uart_result(fits, bit)


def framing_name(data_bits, parity, stop=1):
    return "%d%s%d" % (data_bits, {None: "N", 0: "E", 1: "O"}[parity], stop)


def uart_result(fits, bit):
    """Choose among the framings that fit the waveform, and say which others fit too."""
    chosen = next(iter(fits))                                  # the order they were tried in: 8N1 first
    if chosen == (8, None) and len(set(v for _, v in fits[chosen])) >= 8:
        # Varied bytes whose top bit always makes the parity right are 7 data bits and parity, not chance.
        chosen = next((k for k in ((7, 0), (7, 1)) if k in fits), chosen)
    data_bits, parity = chosen
    frames = fits[chosen]
    values = [v for _, v in frames]
    length = 2 + data_bits + (parity is not None)
    gaps = [(b[0] - a[0]) / bit for a, b in zip(frames, frames[1:])]
    stop = 2 if gaps and near(min(gaps), length + 1, 0.04) else 1
    framing = framing_name(data_bits, parity, stop)
    others = [framing_name(*k) for k in fits if k != chosen]
    if stop == 2:
        others.insert(0, framing_name(data_bits, parity))      # one stop bit and a sender that pauses for one bit
    note = ""
    if others:
        note = "also fits %s: a longer capture with varied bytes would settle it. " % ", ".join(others)
    baud = snap(1.0 / bit, STANDARD_BAUD)
    details = {"framing": framing, "also_fits": others, "baud": baud, "data": values}
    if (data_bits, parity) != (8, None):
        return found("UART", note=note + "the shipped UART programs do 8 data bits without parity only", **details)
    return found("UART", "uart_rx", ["pin_in"], baud, note=note + "use uart_tx to send at the same rate", **details)


# ---- several signals ----

def i2c(scl, sda):
    """I2C: START and STOP are data changes while the clock is high; bytes are 9 clocks."""
    events = sorted([(t, 0, i) for i, t in enumerate(scl.edges)] + [(t, 1, i) for i, t in enumerate(sda.edges)])
    transactions, bits, inside = [], [], False
    for t, which, i in events:
        if which == 0:
            if scl.level_after(i) == 1 and inside:
                bits.append(sda.level(t))
        elif scl.level(t) == 1:
            if inside:
                bits = bits[:-1]                               # the clock rise that led to this START or STOP
                if not bits or len(bits) % 9:
                    return None
                groups = [bits[n:n + 9] for n in range(0, len(bits), 9)]
                values = [int("".join(str(b) for b in g[:8]), 2) for g in groups]
                transactions.append({"address": values[0] >> 1, "read": bool(values[0] & 1),
                                     "data": values[1:], "acked": groups[0][8] == 0})
            inside, bits = sda.level_after(i) == 0, []
    if not transactions:
        return None
    rises = [t for i, t in enumerate(scl.edges) if scl.level_after(i) == 1]
    rate = 1.0 / median([b - a for a, b in zip(rises, rises[1:])])
    return found("I2C", "i2c_master_write1", ["pin_line", "pin_sck"], snap(rate, (100000, 400000, 1000000)),
                 note="the chip cannot listen to I2C; this program makes it the master that writes one byte",
                 transactions=transactions)


def clock_bursts(signal):
    """If the signal is a clock sending whole bytes: (bursts of edge times, half period). Else None."""
    edges = signal.edges
    if len(edges) < 16:
        return None
    steps = [b - a for a, b in zip(edges, edges[1:])]
    half = median(steps)
    bursts = [[edges[0]]]
    for step, t in zip(steps, edges[1:]):
        if step > 2.5 * half:
            bursts.append([])
        bursts[-1].append(t)
    if all(len(b) % 16 == 0 for b in bursts) and sum(near(s, half, 0.25) for s in steps if s <= 2.5 * half) >= \
            0.9 * sum(s <= 2.5 * half for s in steps):
        return bursts, half


def spi(signals):
    """signals: {name: Signal}. The clock is the one that pulses in multiples of 8; chip select frames its bursts."""
    clocks = [(len(s.edges), name) for name, s in signals.items() if clock_bursts(s)]
    if not clocks:
        return None
    sck_name = max(clocks)[1]
    sck = signals[sck_name]
    bursts, half = clock_bursts(sck)
    select = None
    for name, s in signals.items():
        if name != sck_name and s.initial == 1 and s.edges and all(
                s.level(b[0]) == 0 and s.level(b[-1]) == 0 and not any(b[0] <= t <= b[-1] for t in s.edges)
                for b in bursts):
            select = name
    data = [n for n in signals if n not in (sck_name, select)]
    if not data:
        return None
    cpol = sck.initial
    # Data changes just after the shifting edge: the trailing edge for CPHA 0, the leading edge for CPHA 1.
    after = [0, 0]                                             # data changes following a [leading, trailing] edge
    for name in data:
        for t in signals[name].edges:
            for b in bursts:
                if b[0] <= t <= b[-1] + half / 2:
                    k = bisect_right(b, t + half / 10) - 1     # a change at the same instant counts as after
                    after[max(k, 0) & 1] += 1
    total = sum(after)
    cpha = 0 if total and after[1] >= 0.9 * total else 1 if total and after[0] >= 0.9 * total else None
    rate = int(0.5 / half + 0.5)
    details = {"sck": sck_name, "cs": select, "data": data, "cpol": cpol, "cpha": cpha, "clock_hz": rate,
               "bytes": sum(len(b) for b in bursts) // 16}
    if cpha is None:
        return found("SPI", note="cannot tell the phase: the data edges do not follow one clock edge", **details)
    mode = cpol * 2 + cpha
    if mode != 0:
        return found("SPI", note="mode %d: the shipped SPI programs are mode 0" % mode, mode=mode, **details)
    return found("SPI", "spi_master_mode0", ["pin_line", "pin_sck", "pin_cs", "pin_in"], rate,
                 note="this makes the chip the controller; spi_peripheral_mode0 makes it the device instead",
                 mode=0, **details)


# ---- the whole capture ----

def timings(signals):
    """What was measured, for the signals that nothing recognized."""
    report = {}
    for name, s in signals.items():
        entry = {"edges": len(s.edges)}
        for level, label in ((0, "low"), (1, "high")):
            widths = sorted(w for _, w, lv in s.pulses() if lv == level)
            groups = []                                        # [first width, count]: widths within 15 % together
            for w in widths:
                if groups and w <= groups[-1][0] * 1.15:
                    groups[-1][1] += 1
                else:
                    groups.append([w, 1])
            entry[label] = [(round(w * 1e6, 3), n) for w, n in sorted(groups, key=lambda g: -g[1])[:5]]
        report[name] = entry
    return report


def detect(signals):
    """signals: {name: Signal} -> a result (see `found`); protocol "unknown" if nothing fits."""
    active = {n: s for n, s in signals.items() if s.edges}
    if len(active) == 1:
        (name, signal), = active.items()
        for recognizer in (nec, one_wire, can, uart):
            result = recognizer(signal)
            if result:
                result["details"]["signal"] = name
                return result
    elif len(active) >= 2:
        names = list(active)
        results = []
        if len(active) == 2:
            for scl, sda in (names, names[::-1]):
                result = i2c(active[scl], active[sda])
                if result:
                    result["details"].update(scl=scl, sda=sda)
                    results.append(result)
                    break
        result = spi(active)
        if result:
            results.append(result)
        if len(results) == 1:
            return results[0]
        if results:
            return found("unknown", note="fits both I2C and SPI: capture more bytes, or add the SPI chip select",
                         timings=timings(signals))
    return found("unknown", note="not recognized; pulse widths in microseconds with their counts",
                 timings=timings(signals))


def command(result):
    """The command that builds the image for a result, with example pins. None if no program fits."""
    if not result["program"]:
        return None
    settings = ["%s=P%d" % (pin, 11 + i) for i, pin in enumerate(result["pins"])]
    if result["bit_rate"]:
        settings.append("bit_rate=%d" % result["bit_rate"])
    return "python sw/compiler/smimage.py programs/%s.sm image.json %s" % (result["program"], " ".join(settings))


def read_csv(path):
    with open(path, encoding="utf-8-sig") as f:
        rows = [line.strip().split(",") for line in f if line.strip()]
    names = [n.strip() for n in rows[0][1:]]
    values = [(float(r[0]), [int(float(v)) for v in r[1:]]) for r in rows[1:]]
    signals = {}
    for k, name in enumerate(names):
        edges, level = [], values[0][1][k]
        for t, levels in values[1:]:
            if levels[k] != level:
                edges.append(t)
                level = levels[k]
        signals[name] = Signal(values[0][1][k], edges)
    return signals


def main(argv):
    if len(argv) != 2:
        print("usage: detect.py capture.csv", file=sys.stderr)
        return 2
    result = detect(read_csv(argv[1]))
    print(result["protocol"])
    for key, value in result["details"].items():
        print("  %s: %s" % (key, value))
    if result["note"]:
        print(result["note"])
    if command(result):
        print("to build the image (choose your own pins):\n  " + command(result))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
