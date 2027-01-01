# SPDX-License-Identifier: Apache-2.0
# An outside check of the wire signals: the tests record pins, and the protocol decoders of sigrok (libsigrokdecode,
# written and used independently of this project) decode them. Needs sigrok-cli on PATH; see test_sigrok.py.

import os
import re
import shutil
import subprocess

from cocotb.triggers import RisingEdge

TRACES = os.path.join(os.path.dirname(os.path.abspath(__file__)), "sigrok_traces")
# One recorded sample per clock. The file says a sample is 1 us long, so a bit of N clocks is N us: 1e6/N bits per
# second for the decoders (16 clocks a bit is 62500).
SAMPLE_RATE = 1_000_000

available = shutil.which("sigrok-cli") is not None
# CI sets SIGROK_REQUIRED=1: there a missing sigrok-cli fails the tests instead of skipping them
skip = not available and not os.environ.get("SIGROK_REQUIRED")


def level(dut, bit, source):
    """The level of uio[bit]: source "out" is what the chip drives (1 while its output is off), "in" what the test's
    models put on the pin (for a wired-AND bus that is the bus itself)."""
    if source == "in":
        return int(dut.uio_in.value) >> bit & 1
    if int(dut.uio_oe.value) >> bit & 1:
        return int(dut.uio_out.value) >> bit & 1
    return 1


class Recorder:
    """Samples named channels every clock. `channels` maps a name to (uio bit, "out" or "in")."""

    def __init__(self, dut, channels):
        self.dut, self.channels = dut, channels
        self.samples = {name: [] for name in channels}
        self.running = True

    async def run(self):
        while self.running:
            await RisingEdge(self.dut.clk)
            for name, (bit, source) in self.channels.items():
                self.samples[name].append(level(self.dut, bit, source))

    def stop(self):
        self.running = False
        return self.samples


def write_vcd(path, samples):
    """A VCD file of the per-clock samples (name -> list of 0/1), one time unit per sample."""
    names = list(samples)
    ids = {name: chr(33 + i) for i, name in enumerate(names)}
    length = max(len(v) for v in samples.values())
    lines = ["$timescale 1 us $end", "$scope module chip $end"]
    lines += ["$var wire 1 %s %s $end" % (ids[n], n) for n in names]
    lines += ["$upscope $end", "$enddefinitions $end"]
    last = {}
    for t in range(length):
        changes = []
        for n in names:
            v = samples[n][t] if t < len(samples[n]) else samples[n][-1]
            if last.get(n) != v:
                changes.append("%d%s" % (v, ids[n]))
                last[n] = v
        if changes:
            lines.append("#%d" % t)
            lines += changes
    lines.append("#%d" % length)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="ascii") as f:
        f.write("\n".join(lines) + "\n")


def decode(name, samples, decoder, annotations):
    """Write the trace to sigrok_traces/<name>.vcd, run `sigrok-cli -P <decoder> -A <annotations>` on it and return the
    annotation texts, in order, without the "<decoder>-1: " prefix."""
    path = os.path.join(TRACES, name + ".vcd")
    write_vcd(path, samples)
    out = subprocess.run(["sigrok-cli", "-I", "vcd", "-i", path, "-P", decoder, "-A", annotations],
                         capture_output=True, text=True, timeout=120, check=False)
    assert out.returncode == 0, f"sigrok-cli failed on {path}:\n{out.stderr}"
    texts = [re.sub(r"^[\w-]+-\d+: ", "", line).strip() for line in out.stdout.splitlines() if line.strip()]
    with open(os.path.join(TRACES, name + ".txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(texts) + "\n")
    return texts


def hex_bytes(texts):
    """Annotations that are plain hex bytes (UART and SPI data), as numbers."""
    return [int(t, 16) for t in texts if re.fullmatch(r"[0-9A-Fa-f]{2}", t)]
