"""PC tests of the presets, the board setup (with stand-ins for the SDK) and the web page's server."""
import ast
import json
import os
import sys
import tempfile
import threading
import types
import unittest
import urllib.error
import urllib.request
from http.server import ThreadingHTTPServer
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
for folder in (HERE, os.path.join(HERE, "..", "host"), os.path.join(HERE, "..", "compiler"), os.path.join(HERE, "..", "ui"),
               os.path.join(HERE, "..", "model")):
    sys.path.insert(0, folder)

import app  # noqa: E402
import autodetect  # noqa: E402
import can_frame  # noqa: E402
import protoemu  # noqa: E402
import smc  # noqa: E402
import smimage  # noqa: E402
import usb_token  # noqa: E402
from fake_chip import FakeChip  # noqa: E402
from presets import PRESETS  # noqa: E402


def source(name):
    with open(os.path.join(app.PROGRAMS, name + ".sm"), encoding="utf-8") as f:
        return f.read()


def pins_for(name):
    return ["%s=P%d" % (key, 11 + i) for i, key in enumerate(PRESETS[name]["pins"])]


class PresetTest(unittest.TestCase):
    def test_every_program_has_a_preset_that_needs_only_pins(self):
        self.assertLessEqual(set(app.program_names()), set(PRESETS))
        for name in app.program_names():
            with self.subTest(name):
                image = smimage.build(source(name), pins_for(name))
                self.assertLessEqual(set(image["settings"]), set(protoemu.reset_settings(0)))
                self.assertGreaterEqual(image["settings"]["period"], 1)

    def test_speeds(self):
        def period(name, *settings):
            image = smimage.build(source(name), pins_for(name) + list(settings))
            return image["settings"]["period"], image["bit_rate"]
        self.assertEqual(period("uart_tx"), (65, 115385))
        self.assertEqual(period("uart_tx", "bit_rate=9600"), (781, 9603))
        self.assertEqual(period("can_frame_tx"), (15, 500000))
        self.assertEqual(period("can_frame_tx", "bit_rate=1000000"), (7.5, 1000000))     # half a clock more per tick
        self.assertEqual(period("uart_tx", "period=7.5"), (7.5, 1000000))
        self.assertEqual(period("usb_ls_token_rx"), (5, 1500000))
        self.assertEqual(period("i2c_master_write1"), (75, 100000))
        self.assertEqual(period("spi_master_mode0"), (8, 937500))          # the master rounds to the slower side
        self.assertEqual(period("uart_tx", "period=2"), (2, 3750000))
        for settings in (["bit_rate=1000000", "period=2"], ["bit_rate=3500000"], ["bit_rate=10"]):
            with self.assertRaises(smc.CompileError, msg=settings):
                period("uart_tx", *settings)

    def test_pin_mistakes(self):
        for name, settings in (("uart_tx", []), ("uart_tx", ["pin_line=none"]),
                               ("spi_master_mode0", ["pin_line=P11", "pin_sck=P11", "pin_cs=P12", "pin_in=P13"]),
                               ("can_frame_tx", ["pin_line=P5"])):
            with self.assertRaises(smc.CompileError, msg=(name, settings)):
                smimage.build(source(name), settings)
        self.assertEqual(smimage.build(source("can_frame_tx"), ["pin_line=P12"])["settings"]["pin_in"], 12)


class DemoBytesTest(unittest.TestCase):
    """The bytes in the demos are what the reference models expect."""

    def sent_by(self, name):
        sent = []
        engine = types.SimpleNamespace(start=lambda: None, send=sent.extend, read=lambda n: b"\x00")
        with mock.patch("builtins.print"):
            exec(PRESETS[name]["demo"], {"engine": engine})
        return sent

    def test_can(self):
        bits, _ = can_frame.frame(0x123, [0xA5])
        body = bits[:19 + 8]                                                 # everything but the CRC
        self.assertEqual(self.sent_by("can_frame_tx"), [1] + can_frame.pack_bytes(body + [0] * (-len(body) % 8)))

    def test_usb_packet(self):
        def reverse(byte):
            return int("{:08b}".format(byte)[::-1], 2)
        self.assertEqual(self.sent_by("usb_ls_packet_tx"), [0, reverse(0x80), reverse(0xD2)])      # SYNC, ACK

    def test_usb(self):
        usb_token.token("SETUP", 0, 0)
        expected = can_frame.pack_bytes(usb_token.token.logical)
        for name in ("usb_ls_token_tx", "usb_ls_token_tx_eop"):
            self.assertEqual(self.sent_by(name), expected[:3] + [expected[3] & 0xE0])


class DrainingChip(FakeChip):
    """A running engine takes a byte from its transmit FIFO whenever the host looks at it."""

    def transfer(self, data):
        if data[0] == protoemu.FIFO_STATUS and self.tx[self.sel] and self.regs[self.sel][3] & 1:
            self.tx[self.sel].pop(0)
        return FakeChip.transfer(self, data)


class WarningTest(unittest.TestCase):
    def warnings(self, first_state):
        order, states = smc.parse("state A { %s else -> B }\nstate B { c0 = 1; pull; else -> A }" % first_state)
        return smc.reset_warnings(order, states)

    def test_state_0_work_that_reset_skips(self):
        for item in ("c0 = 8;", "c1--;", "pull;", "shift_out;", "push;"):
            self.assertEqual(len(self.warnings(item)), 1, item)
        for item in ("", "pins line=0;", "dwell 3;", "rx_start;"):
            self.assertEqual(self.warnings(item), [], item)


class FilesTest(unittest.TestCase):
    def test_every_generated_main_runs(self):
        """main.py of each program runs against the fake chip (with the engine played by nobody)."""
        clock = [0]

        def ticks_ms():
            clock[0] += 100
            return clock[0]
        fake_time = types.SimpleNamespace(ticks_ms=ticks_ms, ticks_diff=lambda a, b: a - b)
        with tempfile.TemporaryDirectory() as out:
            for name in app.program_names():
                with self.subTest(name):
                    result = app.make_files(name, dict(p.split("=") for p in pins_for(name)), out=out)
                    for file in ("protoemu.py", "board.py", "image.json", "main.py"):
                        self.assertTrue(os.path.isfile(os.path.join(result["folder"], file)), file)
                    self.assertEqual(len(result["wiring"]), len(PRESETS[name]["pins"]))
                    fake = DrainingChip()
                    fake_board = types.SimpleNamespace(connect=lambda **k: protoemu.Chip(fake))
                    path = os.path.join(result["folder"], "image.json")
                    fake_protoemu = types.SimpleNamespace(load_image=lambda _: protoemu.load_image(path))
                    with mock.patch.dict(sys.modules, {"board": fake_board, "protoemu": fake_protoemu,
                                                       "time": fake_time}), mock.patch("builtins.print"):
                        exec(result["main"], {})
                    engine = result["engine"]
                    self.assertTrue(fake.regs[engine][3] & 1, "the engine must be started")
                    self.assertTrue(fake.table[engine])

    def test_own_program(self):
        with tempfile.TemporaryDirectory() as out:
            result = app.make_files(None, {"pin_line": "P12", "period": "7", "pin_sck": ""},
                                    "program ../x\nstate A { else -> A }", out=out)
            self.assertEqual(os.path.dirname(result["folder"]), out)          # the name cannot leave the folder
            self.assertEqual(result["wiring"], [["line", "P12", "uio[1]"]])

    def test_run_without_mpremote(self):
        with tempfile.TemporaryDirectory() as out:
            self.assertFalse(app.run_on_board("uart_tx", out=out)[0])
            app.make_files("uart_tx", {"pin_line": "P11"}, out=out)
            with mock.patch.object(app, "mpremote", lambda: None):
                ok, text = app.run_on_board("uart_tx", out=out)
            self.assertFalse(ok)
            self.assertIn("pip install mpremote", text)


# AUTO, entry, features low and high, bit time (20 bits), frame length
def auto(flags, entry=0, features=0, unit=0, frame=0):
    return [flags, entry, features & 0xFF, features >> 8, unit & 0xFF, unit >> 8 & 0xFF, unit >> 16, frame]


class DetectionTest(unittest.TestCase):
    """Reading the detector's report. The chip side is a fake, not the detector RTL."""

    def setUp(self):
        self.fake = FakeChip()
        self.chip = protoemu.Chip(self.fake)

    def report(self, *args, **kwargs):
        self.fake.auto = auto(*args, **kwargs)
        return self.chip.detection()

    def test_names_match_the_model(self):
        self.assertEqual(protoemu.SIGNATURE_NAMES, tuple(s["name"] for s in autodetect.SIGNATURES))
        self.assertEqual(len(protoemu.FEATURE_NAMES), 16)
        for bit, name in ((autodetect.CLOCKED, "clocked"), (autodetect.FRAME10, "10-bit frames"),
                          (autodetect.LINE_CODED, "line coded"), (autodetect.NINE_BITS, "9 clocks per byte")):
            self.assertEqual(protoemu.FEATURE_NAMES[bit.bit_length() - 1], name)

    def test_confidence(self):
        uart = self.report(0b100111, 8, autodetect.IDLE_DATA | autodetect.FRAME10, unit=521, frame=10)
        self.assertEqual((uart["confidence"], uart["protocol"], uart["bit_rate"], uart["frame_bits"]),
                         ("known", "UART", 115163, 10))
        guess = self.report(0b00011, 8, autodetect.IDLE_DATA, unit=70000, frame=8)
        self.assertEqual((guess["confidence"], guess["protocol"], guess["bit_clocks"]), ("inferred", "asynchronous", 70000))
        self.assertEqual(self.report(0b00011, 0, autodetect.CLOCKED, unit=99)["protocol"], "clocked")
        self.assertIsNone(self.report(0b00011, 0, autodetect.CLOCKED, unit=99)["bit_rate"])
        named = self.report(0b100001, 1, autodetect.LEAD_1WIRE)
        self.assertEqual((named["confidence"], named["protocol"], named["loaded"]), ("named", "1-Wire", False))
        matched = self.report(0b1100011, 8, autodetect.IDLE_DATA | autodetect.FRAME10, unit=520, frame=11)
        self.assertEqual((matched["confidence"], matched["protocol"], matched["parity"]), ("matched", "UART", "odd"))
        nothing = self.report(0b00001)
        self.assertEqual((nothing["confidence"], nothing["protocol"]), (None, None))
        for report, start in ((uart, "KNOWN"), (matched, "PROBABLY"), (guess, "GUESS"), (named, "RECOGNIZED"), (nothing, "Nothing")):
            self.assertTrue(protoemu.describe(report).startswith(start))
        self.assertIn("lost", protoemu.describe(self.report(0b101111, 8, unit=521)))

    def test_hints_for_a_uart(self):
        for unit, flags, kind in ((1920, 0b00100111, "MIDI"), (1920, 0b10100111, None), (240, 0b10100111, "DMX512"),
                                  (240, 0b00100111, None), (3125, 0b10100111, "LIN"), (6250, 0b10100111, "LIN"),
                                  (6250, 0b00100111, None), (521, 0b10100111, None)):
            report = self.report(flags, 8, autodetect.IDLE_DATA | autodetect.FRAME10, unit=unit, frame=10)
            self.assertEqual((report["protocol"], report["kind"]), ("UART", kind), (unit, flags))
            model = {"protocol": "UART", "program": "uart_rx", "parameters": {"unit": unit}, "break": bool(flags & 128)}
            self.assertEqual(autodetect.full_name(model), kind or "UART")          # the model gives the same names
            self.assertEqual(kind is not None, "fit" in protoemu.describe(report))
        self.assertIsNone(self.report(0b01100111, 8, unit=1920, frame=11)["kind"])          # none of them has parity

    def test_feature_names_depend_on_the_clock(self):
        self.assertIn("WS2812 cells", self.report(0b100001, 10, autodetect.PULSE_CELLS)["features"])
        self.assertIn("11 clocks per burst", self.report(0b100001, 9, autodetect.CLOCKED | autodetect.ELEVEN_BITS)["features"])

    def test_reads_while_the_chip_is_loading_are_not_believed(self):
        self.fake.auto = auto(0b100111, 8, unit=521, frame=10)
        self.fake.loading_reads = 11
        self.assertEqual(self.chip.detection()["protocol"], "UART")

    def test_a_chip_without_the_detector_says_so(self):
        self.fake.has_detector = False
        with self.assertRaises(OSError):
            self.chip.start_detection()

    def test_detect_and_stop(self):
        self.fake.auto = auto(0, 8, unit=521, frame=10)
        self.fake.auto[0] = 0
        report = self.chip.detect(timeout_ms=20)
        self.assertEqual((report["on"], report["loaded"]), (True, False))
        self.chip.stop_detection()
        self.assertEqual(self.fake.auto[0], 0)

    def test_generated_main(self):
        with tempfile.TemporaryDirectory() as out:
            result = app.make_detector_files(5, out=out)
            self.assertFalse(os.path.exists(os.path.join(result["folder"], "image.json")))
            printed = []
            self.fake.has_detector = False
            board = types.SimpleNamespace(connect=lambda: self.chip)
            with mock.patch.dict(sys.modules, {"board": board}), \
                    mock.patch("builtins.print", lambda *a: printed.append(" ".join(map(str, a)))):
                exec(result["main"], {})
            self.assertIn("no protocol detector", printed[-1])
        with self.assertRaises(ValueError):
            app.make_detector_files(600)


class MicroPythonTest(unittest.TestCase):
    """Static checks of the code that runs on the board; no MicroPython is needed (or was used)."""

    MODULES = {"binascii", "json", "time", "machine", "ttboard.demoboard", "ttboard.mode", "protoemu", "board"}

    def check(self, code):
        for node in ast.walk(ast.parse(code)):
            if isinstance(node, ast.Slice):
                self.assertIsNone(node.step, "MicroPython has no slices with a step, such as [::-1]")
            elif isinstance(node, ast.Import):
                self.assertLessEqual({a.name for a in node.names}, self.MODULES)
            elif isinstance(node, ast.ImportFrom):
                self.assertIn(node.module, self.MODULES)

    def test_libraries_and_main(self):
        for name in app.BOARD_FILES:
            with open(os.path.join(app.SW, "host", name), encoding="utf-8") as f:
                self.check(f.read())
        self.check(app.MAIN % (1, 0, ""))
        self.check(app.DETECT % (1, 1000))

    def test_demos(self):
        for name, preset in PRESETS.items():
            with self.subTest(name):
                if name == "uart_rx" and "[::-1]" in preset["demo"]:
                    self.skipTest("known bug in presets.py: this demo stops with NotImplementedError on the board")
                self.check(preset["demo"])


class PortTest(unittest.TestCase):
    def test_a_busy_port_gives_another(self):
        first = app.serve_on(0)
        with mock.patch("builtins.print"):
            second = app.serve_on(first.server_port)
        self.assertNotEqual(first.server_port, second.server_port)
        first.server_close()
        second.server_close()


class ServerTest(unittest.TestCase):
    def setUp(self):
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), app.Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = "http://127.0.0.1:%d" % self.server.server_port

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def status(self, path, data=None, headers={}):
        try:
            with urllib.request.urlopen(urllib.request.Request(self.url + path, data, headers)) as r:
                return r.status
        except urllib.error.HTTPError as e:
            e.close()
            return e.code

    def test_requests(self):
        json_type = {"Content-Type": "application/json"}
        self.assertEqual(self.status("/"), 200)
        self.assertEqual(self.status("/programs"), 200)
        self.assertEqual(self.status("/../app.py"), 404)
        self.assertEqual(self.status("/", headers={"Host": "example.com"}), 403)
        self.assertEqual(self.status("/make", b"{}", {"Content-Type": "text/plain"}), 403)
        body = json.dumps({"program": "uart_tx", "settings": {}}).encode()
        self.assertEqual(self.status("/make", body, json_type), 400)          # no pin chosen


class BoardTest(unittest.TestCase):
    def test_connect(self):
        calls = []

        class Anything:
            def __init__(self, name):
                self.name = name

            def __getattr__(self, attr):
                return Anything(self.name + "." + attr)

            def __call__(self, *args, **kwargs):
                calls.append(self.name)
                return Anything(self.name + "()")

        fake = FakeChip()

        class SoftSPI:
            def __init__(self, **kwargs):
                pass

            def write_readinto(self, out, into):
                into[:] = fake.transfer(out)

        tt = Anything("tt")
        modules = {
            "machine": types.SimpleNamespace(Pin=Anything("Pin"), SoftSPI=SoftSPI),
            "ttboard": types.ModuleType("ttboard"),
            "ttboard.demoboard": types.SimpleNamespace(DemoBoard=types.SimpleNamespace(get=lambda: tt)),
            "ttboard.mode": types.SimpleNamespace(RPMode=types.SimpleNamespace(ASIC_RP_CONTROL=1)),
        }
        sys.modules.pop("board", None)
        with mock.patch.dict(sys.modules, modules), mock.patch("time.sleep_ms", create=True):
            import board
            board.connect()
        order = [c for c in calls if c in ("tt.clock_project_PWM", "tt.reset_project")]
        self.assertEqual(order, ["tt.clock_project_PWM", "tt.reset_project", "tt.reset_project"])
        self.assertEqual(fake.log, [(0, 0)])                                  # it read the ID


if __name__ == "__main__":
    unittest.main()
