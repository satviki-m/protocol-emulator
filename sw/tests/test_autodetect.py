"""The on-chip detector's reference model (sw/model/autodetect.py) on synthesized waveforms."""
import os
import random
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
for folder in (os.path.join(HERE, "..", "model"), os.path.join(HERE, "..", "compiler")):
    sys.path.insert(0, folder)

import autodetect  # noqa: E402
import can_frame  # noqa: E402
import stress  # noqa: E402

US = 1e-6
CLOCK = 60000000


class Wave:
    """Build signals by setting levels at increasing times."""

    def __init__(self, **initial):
        self.t = 100 * US
        self.initial = initial
        self.now = dict(initial)
        self.edges = {name: [] for name in initial}

    def set(self, **levels):
        for name, level in levels.items():
            if level != self.now[name]:
                self.edges[name].append(self.t)
                self.now[name] = level

    def wait(self, seconds):
        self.t += seconds

    def segments(self, pins, clock, jitter=0.0, seed=1, tail=0.03):
        """(a, b, clocks) runs as the detector sees them; `pins` names the signals on pin A and pin B (or None)."""
        rng = random.Random(seed)
        changes = []
        for k, name in enumerate(pins):
            for t in self.edges.get(name, []):
                changes.append((round((t + rng.uniform(-jitter, jitter)) * clock), k))
        levels = [self.initial.get(name, 1) for name in pins]
        runs, last = [], 0
        for when, k in sorted(changes):
            if when > last:
                runs.append((levels[0], levels[1], when - last))
                last = when
            levels[k] ^= 1
        runs.append((levels[0], levels[1], int(tail * clock)))
        return runs


def uart(data, baud, data_bits=8, parity=None, stop=1, gap=0, error=1.0):
    wave, bit = Wave(rx=1), error / baud
    for byte in data:
        bits = [0] + [(byte >> i) & 1 for i in range(data_bits)]
        if parity is not None:
            bits.append((sum(bits) + parity) & 1)
        for level in bits + [1] * stop:
            wave.set(rx=level)
            wave.wait(bit)
        wave.wait(gap * bit)
    return wave


def i2c(transactions, rate):
    wave, quarter = Wave(a=1, b=1), 0.25 / rate                    # a = SCL, b = SDA
    for values in transactions:
        wave.set(b=0)                                              # START
        wave.wait(quarter)
        wave.set(a=0)
        for value in values:
            for bit in [(value >> i) & 1 for i in range(7, -1, -1)] + [0]:        # 8 bits and ACK
                wave.wait(quarter)
                wave.set(b=bit)
                wave.wait(quarter)
                wave.set(a=1)
                wave.wait(2 * quarter)
                wave.set(a=0)
        wave.wait(quarter)
        wave.set(b=0)
        wave.wait(quarter)
        wave.set(a=1)
        wave.wait(quarter)
        wave.set(b=1)                                              # STOP
        wave.wait(20 * quarter)
    return wave


def spi(data, rate, mode, chip_select=True):
    cpol, cpha = mode >> 1, mode & 1
    wave, half = Wave(cs=1, clk=cpol, mosi=1), 0.5 / rate
    for byte in data:
        if chip_select:
            wave.set(cs=0)
        wave.wait(half)
        for i in range(7, -1, -1):
            bit = (byte >> i) & 1
            if cpha == 0:
                wave.set(mosi=bit)
                wave.wait(half)
                wave.set(clk=1 - cpol)
                wave.wait(half)
                wave.set(clk=cpol)
            else:
                wave.set(clk=1 - cpol)
                wave.wait(half / 10)
                wave.set(mosi=bit)
                wave.wait(half * 0.9)
                wave.set(clk=cpol)
                wave.wait(half)
        wave.wait(half)
        wave.set(cs=1)
        wave.wait(8 * half)
    return wave


def can(frames, rate, error=1.0, extra=()):
    wave, bit = Wave(bus=1), error / rate
    for identifier, data in frames:
        _, wire = can_frame.frame(identifier, data)
        for level in wire + [1, 0, 1] + [1] * 10:                  # CRC delimiter, ACK, delimiter, EOF, gap
            wave.set(bus=level)
            wave.wait(bit)
    return wave


def one_wire(command):
    wave = Wave(dq=1)

    def low(width, high):
        wave.set(dq=0)
        wave.wait(width * US)
        wave.set(dq=1)
        wave.wait(high * US)
    low(500, 30)                                                   # reset
    low(120, 300)                                                  # presence
    for i in range(8):
        low(*((6, 64) if command >> i & 1 else (65, 8)))
    low(6, 64)
    return wave


def nec(address, command, repeat=False):
    wave = Wave(ir=1)

    def mark(width, space):
        wave.set(ir=0)
        wave.wait(width * US)
        wave.set(ir=1)
        wave.wait(space * US)
    mark(9000, 4500)
    for byte in (address, address ^ 0xFF, command, command ^ 0xFF):
        for i in range(8):
            mark(562, 1687 if byte >> i & 1 else 562)
    mark(562, 40000)
    if repeat:
        mark(9000, 2250)
        mark(562, 1000)
    return wave


def detect(wave, a, b=None, jitter=0.0, clock=CLOCK):
    runs = wave.segments((a, b), clock, jitter)
    detector = autodetect.Detector(clock, levels=runs[0][:2])
    for run in runs:
        detector.segment(*run)
    if not detector.done:
        detector.finish()
    return detector.result()


def bursts(data, baud, burst=6, **kwargs):
    """UART-like bytes in bursts with a pause between them, as messages usually come."""
    wave = None
    for i in range(0, len(data), burst):
        part = uart(data[i:i + burst], baud, **kwargs)
        if wave is None:
            wave = part
        else:
            offset = wave.t + 30.0 / baud - 100 * US
            wave.edges["rx"] += [t + offset for t in part.edges["rx"]]
            wave.t = part.t + offset
    return wave


def made_up_async(words, bit, data_bits, idle=1):
    """A protocol nobody has defined: start bit (not idle), `data_bits` bits, stop (idle), its own bit time."""
    wave = Wave(rx=idle)
    for word in words:
        for level in [1 - idle] + [(word >> i) & 1 for i in range(data_bits - 1, -1, -1)] + [idle]:
            wave.set(rx=level)
            wave.wait(bit)
        wave.wait(bit * 14)
    return wave


RNG = random.Random(7)
BYTES = [RNG.randrange(256) for _ in range(48)]


class KnownTest(unittest.TestCase):
    def known(self, result, name):
        self.assertEqual((result["protocol"], result["matched"]), (name, True), result)
        return result["parameters"]

    def test_uart(self):
        for baud in (9600, 115200, 921600):
            for error in (0.985, 1.015):
                with self.subTest(baud=baud, error=error):
                    p = self.known(detect(bursts(BYTES, baud, error=error), "rx", jitter=0.02 / baud), "UART")
                    self.assertEqual(p["frame_length"], 10)
                    self.assertLessEqual(abs(p["period"] - CLOCK / baud / 8), 0.02 * CLOCK / baud / 8 + 1)

    def test_i2c_on_either_pin_order(self):
        wave = i2c([[0xA0, 0x12, 0x34], [0x3D, 0x55]] * 3, 400000)
        for a, b, clock_pin in (("b", "a", 1), ("a", "b", 0)):
            p = self.known(detect(wave, a, b), "I2C")
            self.assertEqual((p["clock_pin"], p["sample"], p["frame_bits"]), (clock_pin, "rising", 9))

    def test_spi_modes(self):
        for mode in range(4):
            wave = spi(BYTES[:12], 1000000, mode, chip_select=False)
            p = self.known(detect(wave, "mosi", "clk"), "SPI mode %d" % mode)
            self.assertEqual(p["sample"], "rising" if mode in (0, 3) else "falling")

    def test_can(self):
        frames = [(0x123, [0xA5]), (0x2A3, [0x11, 0x00, 0xFF]), (0x7FF, [0xFF] * 8), (0x555, [0x0F])]
        for rate in (125000, 250000, 500000):
            p = self.known(detect(can(frames, rate), "bus", jitter=0.02 / rate), "CAN")
            self.assertEqual(p["period"], CLOCK // rate // 8)

    def test_1_mbit(self):
        frames = [(0x123, [0xA5]), (0x2A3, [0x11, 0x00, 0xFF]), (0x7FF, [0xFF] * 8), (0x555, [0x0F])]
        for wave, pin, name in ((can(frames, 1000000), "bus", "CAN"), (bursts(BYTES, 1000000), "rx", "UART")):
            self.assertEqual(self.known(detect(wave, pin), name)["period"], 7.5)

    def test_parity(self):
        for parity in (0, 1):
            result = detect(uart(BYTES * 2, 115200, parity=parity, gap=1), "rx")
            self.assertEqual((self.known(result, "UART")["parity"], result["program"]), (parity, "uart_rx_parity"))

    def test_named_but_too_fast_to_receive(self):
        result = detect(spi(BYTES[:12], 10000000, 0, False), "mosi", "clk")
        self.assertEqual((result["protocol"], result["program"]), ("SPI mode 0", None), result)

    def test_one_wire(self):
        self.known(detect(one_wire(0xCC), "dq"), "1-Wire")

    def test_nec(self):
        self.known(detect(nec(0x04, 0x45), "ir"), "NEC infrared")


class MoreProtocolsTest(unittest.TestCase):
    """The traffic of stress.py for the protocols that are only named, and for the three that are a special UART."""

    def test_named(self):
        for kind in ("PS/2", "WS2812", "USB low-speed", "Manchester"):
            for condition in ("clean", "start mid-message"):
                for seed in range(6):
                    with self.subTest(kind=kind, condition=condition, seed=seed):
                        result = stress.detect(stress.make_case(kind, condition, seed)[0])
                        self.assertEqual((result["protocol"], result["matched"], result["program"]), (kind, True, None))

    def test_special_uarts(self):
        for kind in ("MIDI", "LIN", "DMX512"):
            for seed in range(6):
                with self.subTest(kind=kind, seed=seed):
                    result = stress.detect(stress.make_case(kind, "clean", seed)[0])
                    self.assertEqual((result["protocol"], result["program"]), ("UART", "uart_rx"))
                    if kind != "DMX512":                       # which may never rest for the 10 bits the receiver waits for
                        self.assertTrue(result["known"])
                    self.assertEqual(autodetect.full_name(result), kind)

    def test_others_are_not_taken_for_them(self):
        new = {s["name"] for s in autodetect.SIGNATURES[9:]} | {"MIDI", "LIN", "DMX512"}
        for kind in set(stress.TRAFFIC) - new:
            for seed in range(4):
                with self.subTest(kind=kind, seed=seed):
                    result = stress.detect(stress.make_case(kind, "clean", seed)[0])
                    self.assertNotIn(autodetect.full_name(result) if "break" in result else None, new)


class MadeUpProtocolTest(unittest.TestCase):
    def test_asynchronous(self):
        for bit_us, data_bits, idle in ((37.0, 6, 1), (3.3, 8, 0), (250.0, 7, 0), (11.1, 5, 1)):
            with self.subTest(bit_us=bit_us, data_bits=data_bits, idle=idle):
                words = [b & ((1 << data_bits) - 1) for b in BYTES]
                result = detect(made_up_async(words, bit_us * US, data_bits, idle), "rx", jitter=0.02 * bit_us * US)
                p = result["parameters"]
                self.assertEqual((result["protocol"], result["matched"], result["program"]), ("asynchronous", False, "uart_rx"))
                self.assertEqual((p["frame_length"], p["idle"]), (data_bits + 2, idle))
                self.assertLess(abs(p["unit"] - bit_us * US * CLOCK), 0.05 * bit_us * US * CLOCK)

    def test_clocked_with_its_own_framing(self):
        """A 24-bit word per burst, clock idle high, data changing while the clock is high: nobody's protocol."""
        wave = Wave(d=0, c=1)
        for word in (0xA5C30F, 0x123456, 0xFEDCBA):
            for i in range(23, -1, -1):
                wave.set(d=word >> i & 1)
                wave.wait(1 * US)
                wave.set(c=0)
                wave.wait(1 * US)
                wave.set(c=1)
            wave.wait(20 * US)
        result = detect(wave, "d", "c")
        p = result["parameters"]
        self.assertEqual((p["clock_pin"], p["sample"], p["idle_clock"], p["frame_bits"]), (1, "falling", 1, 8))
        self.assertEqual(result["program"], "clocked_rx")
        # it is indistinguishable from SPI mode 2, and is reported as that: the frame length is not part of a signature
        self.assertEqual(result["protocol"], "SPI mode 2")

    def test_clocked_that_matches_no_signature(self):
        wave = Wave(d=1, c=0)
        for byte in BYTES[:8]:
            for i in range(8):
                wave.set(c=1)
                wave.wait(0.5 * US)
                wave.set(d=byte >> i & 1)                    # changes while high and, below, while low
                wave.wait(0.5 * US)
                wave.set(c=0)
                wave.wait(0.3 * US)
                wave.set(d=byte >> (i ^ 1) & 1)
                wave.wait(0.7 * US)
            wave.wait(10 * US)
        result = detect(wave, "d", "c")
        # data that changes in both halves of the clock gives no edge to sample on: better silent than wrong
        self.assertEqual((result["protocol"], result["matched"], result["program"]), ("unknown", False, None))

    def test_what_it_will_not_guess(self):
        rng = random.Random(3)
        noise = Wave(rx=1)
        for _ in range(300):
            noise.wait(rng.uniform(2, 60) * US)
            noise.set(rx=1 - noise.now["rx"])
        for name, wave in (("noise", noise), ("one byte", uart([0x41], 9600))):
            with self.subTest(name):
                result = detect(wave, "rx")
                self.assertEqual((result["protocol"], result["matched"], result["program"]), ("unknown", False, None))

    def test_random_noise_is_never_a_known_protocol(self):
        for seed in range(40):
            rng = random.Random(seed)
            wave = Wave(a=1, b=1)
            for _ in range(300):
                wave.wait(rng.uniform(0.3, 50) * US)
                name = rng.choice("ab")
                wave.set(**{name: 1 - wave.now[name]})
            for b in ("b", None):
                with self.subTest(seed=seed, b=b):
                    self.assertFalse(detect(wave, "a", b)["matched"])


class ModelTest(unittest.TestCase):
    def test_runs_of_clocks_equal_single_clocks(self):
        runs = bursts(BYTES[:6], 1000000, burst=3).segments(("rx", None), CLOCK, tail=0.0005)
        fast, slow = autodetect.Detector(CLOCK), autodetect.Detector(CLOCK)
        for a, b, n in runs:
            fast.segment(a, b, n)
            for _ in range(n):
                slow.step(a, b)
            for x, y in ((fast, slow),):
                self.assertEqual((x.unit, x.units, x.sub, x.measured, x.off_grid, x.quiet, x.pins[0].width,
                                  [(f.streak, f.best, f.running, f.bits) for f in x.frames]),
                                 (y.unit, y.units, y.sub, y.measured, y.off_grid, y.quiet, y.pins[0].width,
                                  [(f.streak, f.best, f.running, f.bits) for f in y.frames]))

    def test_it_decides_on_silence_or_on_enough_edges(self):
        detector = autodetect.Detector(CLOCK)
        for i in range(autodetect.MIN_EDGES):
            detector.segment(i & 1, 1, 100)
        self.assertFalse(detector.done)
        detector.segment(detector.pins[0].level, 1, autodetect.SAT)
        self.assertTrue(detector.done)

    def test_signatures_are_masked_compares(self):
        for signature in autodetect.SIGNATURES:
            self.assertEqual(signature["value"] & ~signature["mask"], 0)
            self.assertLess(signature["mask"], 1 << 16)
            self.assertIs(autodetect.match(signature["value"], (signature,)), signature)

    def test_no_features_match_two_signatures(self):
        for i, one in enumerate(autodetect.SIGNATURES):
            for other in autodetect.SIGNATURES[i + 1:]:
                self.assertTrue((one["value"] ^ other["value"]) & one["mask"] & other["mask"], (one["name"], other["name"]))

    def test_every_rate_is_received_within_its_tolerance(self):
        for lowest, highest, _, period, rate in autodetect.RATE_WINDOWS:
            for bit in (lowest, highest, CLOCK / rate):
                self.assertLess(abs(8 * period / bit - 1), 0.034)

    def test_loader(self):
        for name in ("clocked_rx", "clocked_rx9", "uart_rx", "can_frame_rx_var"):
            result = {"program": name, "parameters": {"sample": "falling", "data_pin": 0, "clock_pin": 1,
                                                      "frame_length": 8, "idle": 0, "period": 65}}
            image = autodetect.load(result)
            self.assertTrue(0 < len(image["table"]) <= 32)
            self.assertFalse({"pin_line", "pin_sck", "pin_cs"} & set(image["settings"]), "it must only listen")

    def test_calibration_byte(self):
        self.assertEqual(autodetect.calibrate(0x01), "as sent")
        self.assertEqual(autodetect.calibrate(0x80), "mirrored")
        self.assertEqual(autodetect.calibrate(0xE0, data_bits=6), "mirrored")    # bits above the word are ignored
        self.assertIsNone(autodetect.calibrate(0x42))


def watch(result, wave, pins, enable=1, gate=None):
    """Run the transmit gate over a waveform, with the enable pin low first and then at `enable`."""
    runs = wave.segments(pins + (None,) * (2 - len(pins)), CLOCK)
    runs[-1] = runs[-1][:2] + (min(runs[-1][2], CLOCK // 1000),)          # 1 ms of quiet at the end, not the 30
    if gate is None:
        gate = autodetect.TxGate(result, levels=runs[0][:2])
        gate.segment(runs[0][0], runs[0][1], 0, 1)
    for a, b, n in runs:
        gate.segment(a, b, enable, n)
    return gate


def traffic():
    """(name, waveform, pins) long enough to confirm, one for every protocol that may ever send."""
    frames = [(0x100 + i, [i, 0xA5]) for i in range(40)]
    return (("UART", uart(BYTES, 115200, gap=1), ("rx",)),
            ("I2C", i2c([[0xA0, i] for i in range(40)], 100000), ("b", "a")),
            ("CAN", can(frames, 500000), ("bus",)))


class CleanUartTest(unittest.TestCase):
    """The arithmetic between the proofs of formal/clean_uart. Together they say: a clean 8N1 signal becomes known."""

    # rate: how far the sender's clock may be off, in 1/1000, with edges 0.4 % of a bit early or late
    REAL_SENDERS = {1200: 12, 2400: 12, 4800: 12, 9600: 12, 19200: 12, 38400: 12, 57600: 12, 115200: 12}
    # at higher rates only bit times of a whole number of clocks are covered: these
    WHOLE_CLOCKS = {230400: (257, 264), 460800: (130, 132), 921600: (65, 65), 1000000: (60, 60)}

    def check_bit_time(self, t, rate):
        """A sender with t clocks per bit whose levels are off by d at most: what clean_uart_proof.v lets the unit be."""
        d = t // 58
        rows = [r for r in autodetect.RATE_WINDOWS if not r[2] and r[0] <= t + d and r[1] >= t - d]
        self.assertEqual({r[4] for r in rows}, {rate}, t)                      # no other rate's window
        self.assertEqual(sum(min(r[1], t + d) - max(r[0], t - d) + 1 for r in rows), 2 * d + 1, t)     # and all covered
        for row in rows:
            loaded = 8 * row[3]
            self.assertLessEqual(abs(loaded - t) * 52, t)                      # what clean_watch_proof.v asks for
            # formal/uart_rx: data bit i is read 11 + 8i ticks after the tick that saw the start bit, the stop bit 76 ticks
            # after it, so up to a tick later than that after the edge. Edges are off by d each, from the one before.
            tick = loaded / 8
            for bit, read in [(1 + i, 11 + 8 * i) for i in range(8)] + [(9, 76)]:
                self.assertGreater(read * tick - 0.5, bit * t + (bit + 1) * d if bit < 9 else 8.5 * t + 9 * d)
                self.assertLess((read + 1) * tick + 0.5, (bit + 1) * (t - d))

    def test_every_real_sender_up_to_115200(self):
        for rate, off in self.REAL_SENDERS.items():
            exact = CLOCK / rate
            for t in range(round(exact * (1 - off / 1000)), round(exact * (1 + off / 1000)) + 1):
                self.check_bit_time(t, rate)
                # its bit time lies within half a clock of t, a level has 9 bits at most between two edges that count, and
                # an edge is seen up to a clock late: all that has to fit into d
                self.assertLessEqual(9 * 0.5 + 1 + 0.004 * t, t // 58)

    def test_whole_clocks_above(self):
        for rate, (first, last) in self.WHOLE_CLOCKS.items():
            for t in range(first, last + 1):
                self.check_bit_time(t, rate)


class CheckerTest(unittest.TestCase):
    """`known`: the frames received after the match obey the protocol, and none has been wrong since."""

    def checked(self, wave, pins, *more):
        """The checker of the receiver found in `wave`, after watching `wave` and then each of `more`."""
        checker = autodetect.Checker(detect(wave, *pins), (1, 1))
        seen = []
        for w in (wave,) + more:
            runs = w.segments(pins + (None,) * (2 - len(pins)), CLOCK)
            for a, b, n in runs[:-1] + [runs[-1][:2] + (CLOCK // 1000,)]:
                checker.segment(a, b, n)
            seen.append(checker.known)
        return seen, checker

    def test_known_after_good_frames_only(self):
        for name, wave, pins in traffic():
            with self.subTest(name):
                self.assertEqual(self.checked(wave, pins)[0], [True])

    def test_one_bad_frame_withdraws_it(self):
        good = uart(BYTES, 115200, gap=1)
        low = Wave(rx=1)
        low.wait(1e-3)
        low.set(rx=0)
        low.wait(10.5 / 115200)                                # no stop bit, and too short for a break
        low.set(rx=1)
        self.assertEqual(self.checked(good, ("rx",), low)[0], [True, False])
        frames = [(0x100 + i, [i, 0xA5]) for i in range(40)]
        wrong_rate = can(frames[:2], 250000)
        self.assertEqual(self.checked(can(frames, 500000), ("bus",), wrong_rate)[0], [True, False])

    def test_a_break_is_not_held_against_it(self):
        good, low = uart(BYTES, 115200, gap=1), Wave(rx=1)
        for bits in (13, 30):
            low.wait(1e-3)
            low.set(rx=0)
            low.wait(bits / 115200)
            low.set(rx=1)
        seen, checker = self.checked(good, ("rx",), low, good)
        self.assertEqual((seen, checker.break_seen, checker.strikes), ([True, True, True], True, 0))
        self.assertFalse(self.checked(good, ("rx",))[1].break_seen)

    def test_wrong_parity_withdraws_it(self):
        even, odd = (uart(BYTES * 2, 115200, parity=p, gap=1) for p in (0, 1))
        seen, checker = self.checked(even, ("rx",), odd, odd)
        self.assertEqual((seen, checker.failed), ([True, False, False], True))

    def test_another_speed_fails(self):
        seen, checker = self.checked(uart(BYTES, 115200, gap=1), ("rx",), uart(BYTES, 57600, gap=1))
        self.assertEqual((seen, checker.failed), ([True, False], True))


class TransmitSafeguardTest(unittest.TestCase):
    def test_allowed_with_every_safeguard(self):
        for name, wave, pins in traffic():
            with self.subTest(name):
                result = detect(wave, *pins)
                self.assertEqual((result["protocol"], result["matched"]), (name, True))
                self.assertTrue(watch(result, wave, pins).allowed)

    def test_each_safeguard_is_needed(self):
        for name, wave, pins in traffic():
            with self.subTest(name):
                result = detect(wave, *pins)
                # 1: the same timing, but not a signature match
                self.assertFalse(watch(dict(result, matched=False), wave, pins).allowed)
                self.assertIsNone(autodetect.load_tx(dict(result, matched=False)))
                # 3: the enable pin low, or high ever since reset
                self.assertFalse(watch(result, wave, pins, enable=0).allowed)
                gate = autodetect.TxGate(result)
                self.assertFalse(watch(result, wave, pins, gate=gate).allowed)
                # 3: lowering it stops at once
                gate = watch(result, wave, pins)
                gate.segment(1, 1, 0, 1)
                self.assertFalse(gate.allowed)

    def test_a_sender_that_falls_silent_loses_the_permission(self):
        for name, wave, pins in traffic():
            with self.subTest(name):
                gate = watch(detect(wave, *pins), wave, pins)
                gate.segment(1, 1, 1, autodetect.SAT)
                self.assertFalse(gate.allowed)

    def test_2_many_frames_in_a_row(self):
        few = uart(BYTES[:autodetect.CONFIRM_FRAMES - 2], 115200, gap=1)
        result = detect(uart(BYTES, 115200, gap=1), "rx")
        self.assertFalse(watch(result, few, ("rx",)).allowed)
        # one disturbance after confirming takes it away again
        gate = watch(result, uart(BYTES, 115200, gap=1), ("rx",))
        self.assertTrue(gate.allowed)
        for level, clocks in ((1, 6000), (0, 100), (1, 6000)):            # a pulse far shorter than a bit
            gate.segment(level, 1, 1, clocks)
        self.assertFalse(gate.allowed)

    def test_another_sender_takes_the_permission_away(self):
        for name, wave, pins in traffic():
            other = {"UART": uart(BYTES[:10], 57600, gap=1), "I2C": i2c([[0xA0]] * 3, 400000),
                     "CAN": can([(1, [2])] * 3, 250000)}[name]
            with self.subTest(name):
                gate = watch(detect(wave, *pins), wave, pins)
                self.assertFalse(watch(None, other, pins, gate=gate).allowed)

    def test_protocols_that_never_send(self):
        for wave, pins in ((spi(BYTES[:40], 1000000, 0, False), ("mosi", "clk")), (nec(4, 5), ("ir",)),
                           (one_wire(0xCC), ("dq",)), (made_up_async([b & 63 for b in BYTES], 20 * US, 6), ("rx",))):
            result = detect(wave, *pins)
            self.assertIsNone(autodetect.load_tx(result))
            self.assertFalse(watch(result, wave, pins).allowed)

    def test_a_uart_reply_never_touches_the_senders_wire(self):
        image = autodetect.load_tx(detect(uart(BYTES, 115200, gap=1), "rx"))
        self.assertEqual(image["settings"]["pin_line"], autodetect.LISTEN_PINS[1])

    def test_pads_only_ever_pull_low(self):
        for wants_low in (False, True):
            for allowed in (False, True):
                self.assertEqual(autodetect.pad(wants_low, allowed), (wants_low and allowed, 0))
        for _, wave, pins in traffic():
            self.assertEqual(autodetect.load_tx(detect(wave, *pins))["settings"]["open_drain"], 1)


class StressFindingsTest(unittest.TestCase):
    """Cases the random stress run (sw/model/stress.py) got wrong before the fixes."""

    def test_zero_bytes_with_parity_are_not_a_pause(self):
        result = detect(uart([0, 3, 0, 5, 0, 9] * 30, 9600, parity=0), "rx")
        self.assertEqual((result["parameters"]["idle"], result["parameters"]["frame_length"]), (1, 11))

    def test_a_short_capture_is_not_enough_for_a_known_uart(self):
        self.assertFalse(detect(uart(BYTES[:4], 57600, parity=0), "rx")["matched"])

    def test_spi_with_a_short_gap_between_bytes(self):
        wave, half = Wave(clk=0, mosi=1), 1 * US
        for byte in BYTES[:30]:
            for i in range(7, -1, -1):
                wave.set(mosi=byte >> i & 1)                          # at the same instant as the falling edge
                wave.wait(half)
                wave.set(clk=1)
                wave.wait(half)
                wave.set(clk=0)
            wave.wait(half)
        for seed in range(3):
            runs = wave.segments(("mosi", "clk"), CLOCK, jitter=0.03 * half, seed=seed)
            detector = autodetect.Detector(CLOCK, levels=runs[0][:2])
            for run in runs:
                detector.segment(*run)
            detector.finish()
            self.assertEqual(detector.result()["protocol"], "SPI mode 0")

    def test_the_glitch_filter(self):
        runs = [(1, 1, 100), (0, 1, 3), (1, 1, 100), (0, 1, 4), (1, 1, 100)]
        self.assertEqual(autodetect.deglitch(runs, 4), [[1, 1, 206], [0, 1, 4], [1, 1, 97]])

    def test_frame_trials_count_mid_bit_strobes(self):
        self.assertEqual(sum(autodetect.mid_bits(t, 1, 100) for t in range(1000)), 10)
        self.assertEqual(autodetect.mid_bits(0, 1000, 100), 10)

    def test_random_traffic_is_rarely_flagged_known_and_wrong(self):
        outcomes = [stress.score(stress.detect(runs), truth) for runs, truth in
                    (stress.make_case(kind, "clean", seed)
                     for kind in stress.TRAFFIC for seed in range(3))]
        self.assertNotIn("LIE", outcomes)
        self.assertGreaterEqual(outcomes.count("right"), 0.9 * len(outcomes))


class AnyTrafficTest(unittest.TestCase):
    def test_uart_without_any_pause(self):
        for baud in (9600, 460800):
            result = detect(uart(BYTES * 3, baud), "rx")
            self.assertEqual((result["protocol"], result["parameters"]["frame_length"]), ("UART", 10))

    def test_listening_starts_in_the_middle(self):
        frames = [(0x100 + i, [i, 0xA5]) for i in range(20)]
        for name, wave, pins in (("UART", uart(BYTES * 3, 115200, gap=1), ("rx", None)),
                                 ("I2C", i2c([[0xA0, i] for i in range(40)], 100000), ("b", "a")),
                                 ("CAN", can(frames, 500000), ("bus", None)),
                                 ("SPI mode 2", spi(BYTES * 2, 1000000, 2, False), ("mosi", "clk"))):
            runs = wave.segments(pins, CLOCK)
            for start in (7, 30, 61, 100):
                with self.subTest(name=name, start=start):
                    detector = autodetect.Detector(CLOCK, levels=runs[start][:2])
                    for run in runs[start:]:
                        detector.segment(*run)
                    detector.finish()
                    self.assertEqual(detector.result()["protocol"], name)


if __name__ == "__main__":
    unittest.main()
