#!/usr/bin/env python3
"""A web page on your own computer that builds everything the board needs.

    python sw/ui/app.py [port] [--no-browser]

Pick a program, pins and a speed. The page writes a folder (sw/ui/out/<program>/) with the upload image, the two
library files and a main.py, shows the wiring, and can copy and run it on the board with `mpremote`.
"""
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from importlib.util import find_spec

HERE = os.path.dirname(os.path.abspath(__file__))
SW = os.path.dirname(HERE)
PROGRAMS = os.path.join(os.path.dirname(SW), "programs")
OUT = os.path.join(HERE, "out")
BOARD_FILES = ["protoemu.py", "board.py"]
sys.path.insert(0, os.path.join(SW, "compiler"))
import smc  # noqa: E402
import smimage  # noqa: E402
from presets import OTHER_DEMO, PRESETS  # noqa: E402

MAIN = """# made by sw/ui/app.py
import time

import board
import protoemu

chip = board.connect(clock_hz=%d)
engine = chip.engine(%d)
engine.load(protoemu.load_image("image.json"))

%s"""

DETECT = """# made by sw/ui/app.py
import board
import protoemu

chip = board.connect()
try:
    print("listening on P11 and P12 for %d seconds: send something now")
    report = chip.detect(timeout_ms=%d)
    print(protoemu.describe(report))
    print("seen:", ", ".join(report["features"]) or "no features")
except OSError as error:
    print(error)
"""


def program_names():
    return sorted(os.path.splitext(os.path.basename(p))[0] for p in glob.glob(os.path.join(PROGRAMS, "*.sm")))


def catalog():
    """What the page needs to know about the shipped programs."""
    keys = ("about", "pins", "rate", "engine")
    return {name: {k: PRESETS[name][k] for k in keys} for name in program_names() if name in PRESETS}


def pin_name(number):
    """'P11' -> where that is on the chip (info.yaml)."""
    if number <= 4:
        return "ui_in[%d]" % (number + 3)
    if number <= 10:
        return "uo_out[%d]" % (number - 3)
    return "uio[%d]" % (number - 11)


def make_files(program, settings, source=None, out=OUT):
    """Build the folder for one program. `program` is a shipped program's name, or None with `source` text."""
    if program is not None:
        if program not in program_names():
            raise smc.CompileError("unknown program")
        with open(os.path.join(PROGRAMS, program + ".sm"), encoding="utf-8") as f:
            source = f.read()
    image = smimage.build(source, ["%s=%s" % item for item in settings.items() if item[1] != ""])
    name = re.sub(r"\W", "_", image["name"] or "my_program")
    preset = PRESETS.get(image["name"])
    folder = os.path.join(out, name)
    os.makedirs(folder, exist_ok=True)
    for file in BOARD_FILES:
        shutil.copy(os.path.join(SW, "host", file), folder)
    with open(os.path.join(folder, "image.json"), "w", encoding="utf-8") as f:
        json.dump(image, f)
    main = MAIN % (image["clock"], image["engine"], preset["demo"] if preset else OTHER_DEMO)
    with open(os.path.join(folder, "main.py"), "w", encoding="utf-8") as f:
        f.write(main)

    labels = preset["pins"] if preset else {"pin_line": "line", "pin_sck": "sck", "pin_cs": "cs",
                                            "pin_in": "input", "pin_in2": "second input",
                                            "pin_select": "select"}
    wiring = [[label, "P%d" % image["settings"][key], pin_name(image["settings"][key])]
              for key, label in labels.items() if image["settings"].get(key, smimage.NO_PIN) != smimage.NO_PIN]
    return {"folder": folder, "wiring": wiring, "bit_rate": image["bit_rate"], "engine": image["engine"],
            "states": len(image["states"]), "main": main, "warnings": image["warnings"],
            "command": "python -m mpremote cp protoemu.py board.py image.json : + run main.py"}


def make_detector_files(seconds=30, out=OUT):
    """Build the folder that asks the chip's detector what is on P11 and P12."""
    seconds = int(seconds)
    if not 1 <= seconds <= 50:                       # run_on_board gives up after 60
        raise ValueError("listen for 1 to 50 seconds")
    folder = os.path.join(out, "detect")
    os.makedirs(folder, exist_ok=True)
    for file in BOARD_FILES:
        shutil.copy(os.path.join(SW, "host", file), folder)
    main = DETECT % (seconds, seconds * 1000)
    with open(os.path.join(folder, "main.py"), "w", encoding="utf-8") as f:
        f.write(main)
    wiring = [["signal, or clock / data A", "P11", pin_name(11)], ["second wire, if there is one", "P12", pin_name(12)]]
    return {"folder": folder, "wiring": wiring, "main": main,
            "command": "python -m mpremote cp protoemu.py board.py : + run main.py"}


def mpremote():
    """The command that runs mpremote, or None."""
    if find_spec("mpremote"):
        return [sys.executable, "-m", "mpremote"]
    path = shutil.which("mpremote")
    return [path] if path else None


def run_on_board(name, out=OUT):
    """Copy a built folder to the board and run its main.py. Returns (ok, text)."""
    folder = os.path.join(out, re.sub(r"\W", "_", name))
    if not os.path.isfile(os.path.join(folder, "main.py")):
        return False, "make the files first"
    tool = mpremote()
    if not tool:
        return False, "mpremote is not installed. Install it with:  python -m pip install mpremote"
    image = ["image.json"] if os.path.isfile(os.path.join(folder, "image.json")) else []      # detection has none
    command = tool + ["cp"] + BOARD_FILES + image + [":", "+", "run", "main.py"]
    try:
        done = subprocess.run(command, cwd=folder, capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        return False, "no answer from the board after 60 seconds"
    return done.returncode == 0, (done.stdout + done.stderr).strip()


class Handler(BaseHTTPRequestHandler):
    def reply(self, status, body, kind="application/json"):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def local(self):
        """Refuse requests addressed to another name: a web site must not be able to reach this server."""
        return self.headers.get("Host", "").split(":")[0] in ("127.0.0.1", "localhost")

    def do_GET(self):
        if not self.local():
            self.reply(403, {"error": "forbidden"})
        elif self.path == "/":
            with open(os.path.join(HERE, "index.html"), encoding="utf-8") as f:
                self.reply(200, f.read(), "text/html")
        elif self.path == "/programs":
            self.reply(200, catalog())
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        # requiring JSON means another web site cannot post here without the browser asking first
        if not self.local() or self.headers.get("Content-Type", "").split(";")[0].strip().lower() != "application/json":
            return self.reply(403, {"error": "forbidden"})
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            if self.path == "/make":
                self.reply(200, make_files(body.get("program"), body.get("settings", {}), body.get("source")))
            elif self.path == "/detect":
                self.reply(200, make_detector_files(body.get("seconds", 30)))
            elif self.path == "/run":
                ok, text = run_on_board(body["name"])
                self.reply(200, {"ok": ok, "text": text})
            else:
                self.reply(404, {"error": "not found"})
        except (smc.CompileError, ValueError, KeyError, OSError) as e:
            self.reply(400, {"error": str(e)})

    def log_message(self, *args):
        pass


class Server(ThreadingHTTPServer):
    allow_reuse_address = os.name != "nt"      # on Windows this would let a second copy share the port, silently


def serve_on(port):
    try:
        return Server(("127.0.0.1", port), Handler)
    except OSError:
        print("port %d is in use (is the page already running?), taking another one" % port)
        return Server(("127.0.0.1", 0), Handler)


def main(argv):
    numbers = [a for a in argv[1:] if a.isdigit()]
    port = int(numbers[0]) if numbers else 8000
    server = serve_on(port)
    url = "http://127.0.0.1:%d/" % server.server_port
    print("open %s  (Ctrl+C to stop)" % url, flush=True)
    if "--no-browser" not in argv:
        webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
