"""The protocol detector on synthesized waveforms (with a sender clock error and edge jitter)."""
import os
import random
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
for folder in (os.path.join(HERE, "..", "detect"), os.path.join(HERE, "..", "compiler"), os.path.join(HERE, "..", "model")):
    sys.path.insert(0, folder)

import can_frame  # noqa: E402
import detect  # noqa: E402
import smimage  # noqa: E402

US = 1e-6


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

    def signals(self, jitter=0.0, seed=1):
        rng = random.Random(seed)
        return {n: detect.Signal(self.initial[n], [t + rng.uniform(-jitter, jitter) for t in self.edges[n]])
                for n in self.initial}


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


TEXT = list(b"Hello, world! 123")


class UartTest(unittest.TestCase):
    def test_bauds(self):
        for baud in (1200, 9600, 38400, 115200, 921600):
            for error in (0.98, 1.0, 1.02):
                with self.subTest(baud=baud, error=error):
                    result = detect.detect(uart(TEXT, baud, error=error).signals(jitter=0.05 / baud))
                    self.assertEqual((result["protocol"], result["details"]["framing"], result["bit_rate"]),
                                     ("UART", "8N1", baud))
                    self.assertEqual(result["details"]["data"], TEXT)

    def test_an_odd_rate_is_reported_as_measured(self):
        result = detect.detect(uart(TEXT, 31250).signals())
        self.assertLess(abs(result["bit_rate"] - 31250), 100)

    def test_framings(self):
        data = [b & 0x7F for b in TEXT]
        for framing, kwargs in (("7E1", dict(data_bits=7, parity=0)), ("7O1", dict(data_bits=7, parity=1)),
                                ("8E1", dict(parity=0)), ("8O1", dict(parity=1)), ("8N2", dict(stop=2))):
            with self.subTest(framing):
                result = detect.detect(uart(data, 9600, **kwargs).signals())
                self.assertEqual(result["details"]["framing"], framing)
                self.assertEqual(result["details"]["data"], data)
                self.assertEqual(result["program"], "uart_rx" if framing == "8N2" else None)

    def test_pauses_between_bytes(self):
        result = detect.detect(uart(TEXT, 9600, gap=7.3).signals())
        self.assertEqual((result["details"]["framing"], result["details"]["data"]), ("8N1", TEXT))


    def test_a_short_capture_says_what_else_fits(self):
        result = detect.detect(uart([0x41, 0x42, 0x44], 9600, data_bits=7, parity=0).signals())
        self.assertIn("7E1", [result["details"]["framing"]] + result["details"]["also_fits"])
        self.assertIn("also fits", result["note"])

    def test_pauses_do_not_bend_the_rate(self):
        for baud in (230400, 460800, 921600):
            for gap in (0.4, 2.6, 5.5):
                result = detect.detect(uart(TEXT, baud, gap=gap, error=1.02).signals())
                self.assertEqual(result["details"]["baud"], baud, (baud, gap))


class OtherProtocolsTest(unittest.TestCase):
    def test_i2c(self):
        for rate in (100000, 400000):
            for swapped in (False, True):
                signals = i2c([[0xA0, 0x12, 0x34], [0x3D]], rate).signals(jitter=0.02 / rate)
                if swapped:                                        # which wire is the clock is found, not told
                    signals = {"b": signals["b"], "a": signals["a"]}
                result = detect.detect(signals)
                self.assertEqual((result["protocol"], result["bit_rate"], result["details"]["scl"]), ("I2C", rate, "a"))
                first, second = result["details"]["transactions"]
                self.assertEqual((first["address"], first["read"], first["data"]), (0x50, False, [0x12, 0x34]))
                self.assertEqual((second["address"], second["read"]), (0x1E, True))

    def test_spi_modes(self):
        for mode in range(4):
            for chip_select in (True, False):
                with self.subTest(mode=mode, cs=chip_select):
                    signals = spi([0x9F, 0x00, 0xA5, 0x3C], 1000000, mode, chip_select).signals(jitter=5e-9)
                    result = detect.detect(signals)
                    d = result["details"]
                    self.assertEqual((result["protocol"], d["sck"], d["mode"], d["bytes"]), ("SPI", "clk", mode, 4))
                    self.assertEqual(d["data"], ["mosi"])
                    self.assertEqual(result["program"], "spi_master_mode0" if mode == 0 else None)

    def test_can(self):
        frames = [(0x123, [0xA5]), (0x000, []), (0x7FF, [0xFF] * 8), (0x2A3, [0x11, 0x00, 0xFF])]
        for rate in (125000, 500000, 1000000):
            for error in (0.995, 1.005):
                with self.subTest(rate=rate, error=error):
                    result = detect.detect(can(frames, rate, error).signals(jitter=0.03 / rate))
                    self.assertEqual((result["protocol"], result["bit_rate"]), ("CAN", rate))
                    self.assertEqual(result["details"]["frames"], frames)

    def test_one_wire(self):
        result = detect.detect(one_wire(0xCC).signals(jitter=1 * US))
        self.assertEqual((result["protocol"], result["details"]["first_byte"], result["program"]), ("1-Wire", 0xCC, None))

    def test_nec(self):
        result = detect.detect(nec(0x04, 0x45, repeat=True).signals(jitter=50 * US))
        self.assertEqual((result["protocol"], result["details"]["frames"], result["details"]["repeats"]),
                         ("NEC infrared", [(0x04, 0x45)], 1))


class UnknownTest(unittest.TestCase):
    def unknown(self, signals):
        result = detect.detect(signals)
        self.assertEqual(result["protocol"], "unknown", result)
        self.assertIsNone(detect.command(result))
        return result["details"]["timings"]

    def test_random_edges(self):
        for seed in range(30):
            rng = random.Random(seed)
            for channels in (1, 2, 3):
                signals = {}
                for k in range(channels):
                    t, edges = 0.0, []
                    for _ in range(rng.randint(2, 200)):
                        t += rng.uniform(1, 80) * US
                        edges.append(t)
                    signals["s%d" % k] = detect.Signal(rng.randint(0, 1), edges)
                with self.subTest(seed=seed, channels=channels):
                    self.unknown(signals)

    def test_a_square_wave_is_not_a_uart(self):
        report = self.unknown({"x": detect.Signal(1, [i * 10 * US for i in range(1, 100)])})
        self.assertEqual(report["x"]["low"], [(10.0, 49)])

    def test_too_little(self):
        self.unknown(uart([0x41], 9600).signals())
        self.unknown({"x": detect.Signal(1, [])})

    def test_can_with_broken_crc(self):
        signals = can([(0x123, [0xA5])], 500000).signals()
        edges = signals["bus"].edges
        signals["bus"] = detect.Signal(1, edges[:6] + edges[8:])          # remove one pulse from the frame
        self.assertNotEqual(detect.detect(signals)["protocol"], "CAN")


class CommandTest(unittest.TestCase):
    def test_every_suggested_program_builds(self):
        results = [detect.detect(w.signals()) for w in
                   (uart(TEXT, 115200), i2c([[0xA0]], 100000), spi([1, 2], 1000000, 0), can([(5, [1])], 500000))]
        for result in results:
            with self.subTest(result["protocol"]):
                words = detect.command(result).split()
                with open(os.path.join(HERE, "..", "..", words[2]), encoding="utf-8") as f:
                    image = smimage.build(f.read(), words[4:])
                self.assertEqual(image["name"], result["program"])

    def test_csv(self):
        wave = uart(TEXT, 9600)
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, "capture.csv")
            with open(path, "w") as f:
                f.write("Time [s],RX\n0,1\n")
                for i, t in enumerate(wave.edges["rx"]):
                    f.write("%.9f,%d\n" % (t, i & 1))
            self.assertEqual(detect.detect(detect.read_csv(path))["bit_rate"], 9600)


if __name__ == "__main__":
    unittest.main()
