"""PC tests of the image builder and the host library:  python -m unittest discover -s sw/tests

The byte-for-byte comparisons run the host code of test/test.py itself (cocotb is replaced by a stub), so they
follow that file if it changes.
"""
import glob
import json
import os
import sys
import tempfile
import types
import unittest
import warnings

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..", "..")
# test/ holds the helper modules that test.py imports
for folder in (HERE, os.path.join(ROOT, "sw", "host"), os.path.join(ROOT, "sw", "compiler"), os.path.join(ROOT, "test")):
    sys.path.insert(0, folder)

import protoemu  # noqa: E402
import smc  # noqa: E402
import smimage  # noqa: E402
from fake_chip import FakeChip  # noqa: E402

PROGRAMS = sorted(glob.glob(os.path.join(ROOT, "programs", "*.sm")))


def import_chip_test():
    """Import test/test.py without cocotb or a simulator."""
    cocotb = types.ModuleType("cocotb")
    cocotb.test = lambda *a, **k: (lambda f: f)
    clock = types.ModuleType("cocotb.clock")
    clock.Clock = None
    triggers = types.ModuleType("cocotb.triggers")
    triggers.ClockCycles = triggers.RisingEdge = None
    stubs = {"cocotb": cocotb, "cocotb.clock": clock, "cocotb.triggers": triggers}
    saved = {name: sys.modules.get(name) for name in stubs}
    sys.modules.update(stubs)
    path = list(sys.path)
    try:
        module = types.ModuleType("chip_test")
        module.__file__ = os.path.join(ROOT, "test", "test.py")
        with open(module.__file__, encoding="utf-8") as f:
            exec(compile(f.read(), module.__file__, "exec"), module.__dict__)
        return module
    finally:
        sys.path[:] = path
        for name, old in saved.items():
            if old is None:
                del sys.modules[name]
            else:
                sys.modules[name] = old


chip_test = import_chip_test()


class Recorder(chip_test.Host):
    """test.py's Host, with the pin-level SPI transfer replaced by a log."""

    def __init__(self):
        self.log = []

    async def xfer(self, tx_bytes):
        self.log.append(tuple(tx_bytes))
        return [0] * len(tx_bytes)


def run(coroutine):
    """Run a coroutine that never really waits."""
    try:
        coroutine.send(None)
    except StopIteration as done:
        return done.value
    raise AssertionError("the coroutine waited")


def image_of(name, *settings):
    with open(os.path.join(ROOT, "programs", name + ".sm"), encoding="utf-8") as f:
        return smimage.build(f.read(), settings, presets=False)


def writes(log):
    return [t for t in log if t[0] & 0x80]


class SameBytesAsTheChipTest(unittest.TestCase):
    def test_table_upload_of_every_program_on_both_engines(self):
        self.assertTrue(PROGRAMS)
        for path in PROGRAMS:
            name = os.path.splitext(os.path.basename(path))[0]
            for number in (0, 1):
                with self.subTest(program=name, engine=number):
                    theirs = Recorder()
                    with warnings.catch_warnings():
                        warnings.simplefilter("ignore", ResourceWarning)      # test.py does not close the program file
                        run(theirs.load_program(number, name))
                    ours = FakeChip()
                    protoemu.Chip(ours).engine(number).load_table(image_of(name)["table"])
                    self.assertEqual(ours.log, theirs.log)

    def test_register_addresses(self):
        names = [n for n in dir(chip_test) if n.isupper() and isinstance(getattr(chip_test, n), int)
                 and hasattr(protoemu, n)]
        self.assertGreater(len(names), 25)
        for name in names:
            self.assertEqual(getattr(protoemu, name), getattr(chip_test, name), name)

    def test_uart_session(self):
        """The same session as test_uart_tx: every write test.py makes, we make too, with send and start identical."""
        t = chip_test
        theirs = Recorder()
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", ResourceWarning)
            run(theirs.load_program(0, "uart_tx"))
        table_end = len(theirs.log)
        for addr, value in ((t.SEL, 0), (t.PIN_LINE, 11), (t.PER_LO, 2), (t.TX, 0x55), (t.TX, 0xA3),
                            (t.CTRL, t.CTRL_ENABLE)):
            run(theirs.write(addr, value))

        ours = FakeChip()
        engine = protoemu.Chip(ours).engine(0)
        engine.load(image_of("uart_tx", "pin_line=P11", "period=2"))
        loaded = len(ours.log)
        engine.send(b"\x55\xa3")
        engine.start()

        table = theirs.log[:table_end]
        start = next(i for i in range(len(ours.log)) if ours.log[i:i + len(table)] == table)
        self.assertLess(start, loaded)
        for transaction in theirs.log[table_end:]:
            self.assertIn(transaction, ours.log)
        sel, tx55, txa3, enable = [theirs.log[table_end + i] for i in (0, 3, 4, 5)]
        self.assertEqual(writes(ours.log[loaded:]), [sel, tx55, txa3, sel, enable])

    def test_ctrl_flags(self):
        t = chip_test
        for flags, value in (
                (("stuffing=1", "nrzi=1", "resync=1"), t.CTRL_ENABLE | t.CTRL_STUFF | t.CTRL_NRZI | t.CTRL_RESYNC),
                (("stuffing=1", "open_drain=1"), t.CTRL_ENABLE | t.CTRL_STUFF | t.CTRL_OPEN_DRAIN)):
            fake = FakeChip()
            engine = protoemu.Chip(fake).engine(1)
            engine.load(image_of("uart_tx", *flags))
            engine.start()
            self.assertEqual(fake.log[-1], (0x80 | t.CTRL, value))


class LoadTest(unittest.TestCase):
    def test_load_stops_a_running_engine_first(self):
        fake = FakeChip()
        engine = protoemu.Chip(fake).engine(0)
        engine.load(image_of("uart_tx"))
        engine.start()
        image = image_of("spi_master_mode0")
        engine.load(image)
        self.assertEqual([fake.table[0][i] for i in range(len(image["table"]))], image["table"])
        self.assertFalse(engine.status()["enabled"])

    def test_nothing_is_left_over_from_the_previous_program(self):
        for number in (0, 1):
            fake = FakeChip()
            engine = protoemu.Chip(fake).engine(number)
            engine.load(image_of("uart_tx"))
            fresh = dict(fake.regs[number])
            self.assertEqual(fresh, FakeChip._reset_regs(number))
            engine.load(image_of("uart_tx", "period=0x1234", "pin_in=P0", "irq_level=6", "crc_width=16",
                                 "crc_poly=0x8005", "crc_init=0xFFFF", "crc_residue=0x800D", "crc_invert=1",
                                 "stuff_limit=6", "stuff_only_ones=1"))
            self.assertEqual([fake.regs[number][a] for a in range(0x18, 0x21)],
                             [16, 0x05, 0x80, 0xFF, 0xFF, 0x0D, 0x80, 1, 0x16])
            self.assertEqual((fake.regs[number][0x04], fake.regs[number][0x05]), (0x34, 0x12))
            engine.load(image_of("uart_tx"))
            self.assertEqual(fake.regs[number], fresh)

    def test_image_survives_json(self):
        image = image_of("can_frame_tx", "pin_line=P11")
        self.assertEqual(json.loads(json.dumps(image)), image)


class BytesTest(unittest.TestCase):
    def setUp(self):
        self.fake = FakeChip()
        self.engine = protoemu.Chip(self.fake).engine(1)

    def test_send_stops_at_a_full_fifo(self):
        with self.assertRaisesRegex(OSError, "8 of 9"):
            self.engine.send(bytes(range(9)), timeout_ms=5)
        self.assertEqual(self.fake.tx[1], list(range(8)))

    def test_send_waits_for_room(self):
        fake, sent = self.fake, []
        transfer = fake.transfer

        def with_engine(data):
            if fake.tx[1] and data[0] == protoemu.FIFO_STATUS:
                sent.append(fake.tx[1].pop(0))
            return transfer(data)
        fake.transfer = with_engine
        self.engine.send(bytes(range(20)))
        self.assertEqual(sent + fake.tx[1], list(range(20)))

    def test_read(self):
        for byte in (1, 0, 3):
            self.fake.receive(1, byte)
        self.assertEqual(self.engine.read(2), b"\x01\x00")
        self.assertEqual(self.engine.read(5, timeout_ms=5), b"\x03")       # only one more arrives
        self.assertEqual(self.engine.read_available(), b"")

    def test_engines_are_independent(self):
        other = protoemu.Chip(self.fake).engine(0)
        self.fake.receive(0, 10)
        self.fake.receive(1, 11)
        self.assertEqual(self.engine.read(1), b"\x0b")
        self.assertEqual(other.read_available(), b"\x0a")

    def test_status_and_overflow(self):
        for byte in range(9):
            self.fake.receive(1, byte)
        self.fake.busy = 2
        status = self.engine.status()
        self.assertTrue(status["busy"] and status["rx_full"] and status["rx_overflow"] and status["tx_empty"])
        self.assertFalse(status["enabled"] or status["rx_empty"] or status["tx_full"])
        self.engine.clear()
        self.assertFalse(self.engine.status()["rx_overflow"])

    def test_check_id(self):
        protoemu.Chip(self.fake).check_id()
        self.fake.transfer = lambda data: bytes(2)
        with self.assertRaises(OSError):
            protoemu.Chip(self.fake).check_id()


class TransportTest(unittest.TestCase):
    def test_one_chip_select_per_access(self):
        events = []

        class Pin:
            def value(self, v):
                events.append(("cs", v))

        class SPI:
            def write_readinto(self, out, into):
                events.append(("spi", bytes(out)))
                into[:] = b"\x00\x5e"

        chip = protoemu.Chip(protoemu.SPITransport(SPI(), Pin()))
        events.clear()
        chip.check_id()
        self.assertEqual(events, [("cs", 0), ("spi", b"\x00\x00"), ("cs", 1)])


class ImageTest(unittest.TestCase):
    def test_words_are_the_compilers(self):
        for path in PROGRAMS:
            with open(path, encoding="utf-8") as f:
                text = f.read()
            _, words = smc.encode(*smc.parse(text), smimage.ABITS)
            table = smimage.build(text, presets=False)["table"]
            self.assertEqual([int.from_bytes(bytes(w), "little") for w in table], words, path)

    def test_config_lines_and_overrides(self):
        text = "program p\nconfig period=65 pin_line=P11\nconfig stuffing=1\nstate A { else -> A }"
        image = smimage.build(text, ["period=7", "pin_cs=none"])
        self.assertEqual(image["name"], "p")
        self.assertEqual(image["settings"], {"period": 7, "pin_line": 11, "stuffing": 1, "pin_cs": 31})
        smc.parse(text)                                        # smc.py accepts the same file

    def test_errors(self):
        good = "state A { else -> A }"
        for settings in ("pin_line=P4", "pin_in=P19", "pin_line=11", "period=65536", "crc_width=0", "irq_level=9",
                         "speed=1", "period", "period=fast"):
            with self.assertRaises(smc.CompileError, msg=settings):
                smimage.build(good, [settings])
        for text in ("", "confg period=1\n" + good, "state A { else -> B }",
                     " ".join("state S%d { else -> S%d }" % (i, (i + 1) % 33) for i in range(33))):
            with self.assertRaises(smc.CompileError, msg=text[:40]):
                smimage.build(text)

    def test_released_signals_stay_off_p5_to_p10(self):
        """A program that releases a signal (pins line=z) records it; P5..P10 cannot stop driving, so both the image
        tool and the host library refuse to put a released signal there."""
        image = image_of("swd_master", "pin_line=P11", "pin_sck=P12", "pin_in=P11")
        self.assertEqual(image["releases"], ["line"])
        self.assertEqual(image_of("uart_tx", "pin_line=P5")["releases"], [])
        with self.assertRaises(smc.CompileError):
            image_of("swd_master", "pin_line=P5", "pin_sck=P12", "pin_in=P11")
        image_of("swd_master", "pin_line=P11", "pin_sck=P5", "pin_in=P11")        # sck is never released: P5 is fine
        engine = protoemu.Chip(FakeChip()).engine(0)
        engine.load(image)
        bad = dict(image, settings=dict(image["settings"], pin_line=7))
        with self.assertRaises(ValueError):
            engine.load(bad)

    def test_host_library_refuses_pins_out_of_range(self):
        """A pin register keeps 5 bits, so 32 or more would wrap onto a real pin: the host library allows 0..18 and 31."""
        engine = protoemu.Chip(FakeChip()).engine(0)
        image = image_of("uart_tx", "pin_line=P11")
        engine.load(image)
        for name, value in (("pin_line", 33), ("pin_in", 19), ("pin_sck", -1)):
            with self.assertRaises(ValueError, msg=name):
                engine.load(dict(image, settings=dict(image["settings"], **{name: value})))
        engine.load(dict(image, settings=dict(image["settings"], pin_in=31)))

    def test_command_line(self):
        with tempfile.TemporaryDirectory() as folder:
            out = os.path.join(folder, "uart.json")
            program = os.path.join(ROOT, "programs", "uart_tx.sm")
            self.assertEqual(smimage.main(["smimage.py", program, out, "pin_line=P11"]), 0)
            with open(program, encoding="utf-8") as f:
                self.assertEqual(protoemu.load_image(out), smimage.build(f.read(), ["pin_line=P11"]))


if __name__ == "__main__":
    unittest.main()
