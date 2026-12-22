"""The demos of docs/bringup.md on the cycle-accurate chip model (test/chip_model.py), with the wiring the guide gives.

The images are built from the guide's own command lines and the two scripts are its own code blocks. No board, no
MicroPython, no real device. It takes about five minutes, so it is skipped unless asked for:

    BRINGUP=1 python -m unittest discover -s sw/tests -p test_bringup.py
"""
import os
import re
import sys
import tempfile
import types
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..")
for folder in (os.path.join(ROOT, "sw", "host"), os.path.join(ROOT, "sw", "compiler"), os.path.join(ROOT, "sw", "ui"),
               os.path.join(ROOT, "test")):
    sys.path.insert(0, folder)

import app  # noqa: E402
import chip_model  # noqa: E402
import protoemu  # noqa: E402
import smimage  # noqa: E402

with open(os.path.join(ROOT, "docs", "bringup.md"), encoding="utf-8") as f:
    GUIDE = f.read()


class ModelBoard:
    """A SPI transport that drives the chip model clock by clock. uio pins have pull-ups."""

    def __init__(self, jumper=False):
        self.chip = chip_model.Chip()
        self.jumper = jumper                        # uo[2] wired to ui[3]
        self.uio, self.ui3 = 0xFF, 0
        self.cycles = 0
        self.p5 = []                                # uo[2] at every clock
        for _ in range(4):
            self._cycle(0, 1, 0, rst_n=0)
        self._run(8, 0, 1, 0)

    def _cycle(self, sck, csn, mosi, rst_n=1):
        ui = sck | csn << 1 | mosi << 2 | self.ui3 << 3
        uo, uio_out, uio_oe = self.chip.cycle(rst_n, ui, self.uio)
        self.uio = (uio_out & uio_oe) | (0xFF & ~uio_oe)
        self.ui3 = uo >> 2 & 1 if self.jumper else 0
        self.p5.append(uo >> 2 & 1)
        self.cycles += 1
        return uo & 1

    def _run(self, clocks, sck, csn, mosi):
        for _ in range(clocks):
            miso = self._cycle(sck, csn, mosi)
        return miso

    def transfer(self, data):
        received = bytearray()
        self._run(8, 0, 0, 0)
        for byte in data:
            value = 0
            for i in range(7, -1, -1):
                bit = byte >> i & 1
                miso = self._run(8, 0, 0, bit)
                self._run(8, 1, 0, bit)
                value = value << 1 | miso
            received.append(value)
        self._run(8, 0, 0, 0)
        self._run(8, 0, 1, 0)
        return bytes(received)

    def wait_ms(self, ms):
        self._run(ms * 60000, 0, 1, 0)


def run(script, wiring, folder):
    """Run Python meant for the board. Returns what it printed, a line per print()."""
    printed = []

    def load_image(name):
        return protoemu_load(os.path.join(folder, name))
    protoemu_load = protoemu.load_image
    modules = {
        "board": types.SimpleNamespace(connect=lambda **k: protoemu.Chip(wiring)),
        "protoemu": types.SimpleNamespace(load_image=load_image),
        "time": types.SimpleNamespace(ticks_ms=lambda: wiring.cycles // 60000, ticks_diff=lambda a, b: a - b),
    }
    # the library on the board asks MicroPython's clock for its timeouts: here that is the model's
    with mock.patch.dict(sys.modules, modules), mock.patch.object(protoemu, "_ticks_ms", modules["time"].ticks_ms), \
            mock.patch.object(protoemu, "_ticks_diff", modules["time"].ticks_diff), \
            mock.patch("builtins.print", lambda *a: printed.append(" ".join(map(str, a)))):
        exec(script, {})
    return printed


def script(name):
    return re.search(r"```python\n(# %s\n.*?)```" % re.escape(name), GUIDE, re.S).group(1)


def decode_uart(samples, bit_clocks):
    received, t = bytearray(), samples.index(1)
    while True:
        try:
            t = samples.index(0, t)
        except ValueError:
            return bytes(received)
        if t + 10 * bit_clocks > len(samples):
            return bytes(received)
        bits = [samples[t + int((i + 1.5) * bit_clocks)] for i in range(9)]
        received.append(sum(b << i for i, b in enumerate(bits[:8])))
        t += int(9.5 * bit_clocks)


SLOW = unittest.skipUnless(os.environ.get("BRINGUP"), "slow: set BRINGUP=1")


@SLOW
class GuideScriptsTest(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        commands = re.findall(r"^python sw/compiler/smimage\.py (\S+) (\S+) (.*)$", GUIDE, re.M)
        self.assertEqual(len(commands), 4)
        for source, out, settings in commands:
            with open(os.path.join(ROOT, source), encoding="utf-8") as f:
                image = smimage.build(f.read(), settings.split())
            with open(os.path.join(self.folder.name, out), "w", encoding="utf-8") as f:
                smimage.json.dump(image, f)

    def test_loopback(self):
        self.assertEqual(run(script("loopback.py"), ModelBoard(), self.folder.name), ["received b'loop!'"])

    def test_can_on_one_wire(self):
        self.assertEqual(run(script("can_demo.py"), ModelBoard(), self.folder.name),
                         ["received [18, 48, 129, 165, 1]", "result [1]"])


@SLOW
class PageDemosTest(unittest.TestCase):
    """The main.py the page writes, for the pins the guide says to choose."""

    def demo(self, program, pins, board):
        with tempfile.TemporaryDirectory() as out:
            result = app.make_files(program, pins, out=out)
            return run(result["main"], board, result["folder"])

    def test_uart_tx(self):
        board = ModelBoard()
        self.assertEqual(self.demo("uart_tx", {"pin_line": "P5"}, board), ["sent"])
        board.wait_ms(2)                                     # the last bytes are still in the FIFO
        self.assertEqual(decode_uart(board.p5, 8 * 65), b"Hello from the protocol emulator\r\n")

    def test_spi_with_the_jumper(self):
        pins = {"pin_line": "P5", "pin_sck": "P6", "pin_cs": "P7", "pin_in": "P0"}
        self.assertEqual(self.demo("spi_master_mode0", pins, ModelBoard(jumper=True)), ["received [159]"])

    def test_i2c_with_nothing_attached(self):
        printed = self.demo("i2c_master", {"pin_line": "P11", "pin_sck": "P12"}, ModelBoard())
        self.assertTrue(printed[0].startswith("no answer"), printed)

    def test_onewire_with_nothing_attached(self):
        self.assertEqual(self.demo("onewire_master", {"pin_line": "P11"}, ModelBoard()),
                         ["no device answered the reset"])

    def test_ws2812_runs(self):
        board = ModelBoard()
        self.assertEqual(self.demo("ws2812_tx", {"pin_line": "P5"}, board), ["sent"])


if __name__ == "__main__":
    unittest.main()
