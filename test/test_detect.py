# SPDX-License-Identifier: Apache-2.0
# The on-chip protocol detector (docs/autodetect.md), through the chip's pins only: it finds out what is on P11, passes
# the bytes out on P5 with no host, and pulls P12 low only when every safeguard holds.

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge, ValueChange

from test import (CTRL, CTRL_ENABLE, CTRL_OPEN_DRAIN, PER_LO, PIN_LINE, SEL, TX, Host)

AUTO, AUTO_ENTRY = 0x28, 0x29
ON, LOADED, KNOWN, LOST, ALLOWED, MATCHED = 1, 2, 4, 8, 16, 32
GATES = os.getenv("GATES") == "yes"            # over a million clocks a test: too slow on the gate netlist
TX_ENABLE, START = 0x20, 0x80                 # ui_in[5] = P2, ui_in[7] = P4
P5_BIT = 520                                  # clocks per bit of the report UART (115200 baud at 60 MHz)


class Wires:
    """P11 = uio[0] and P12 = uio[1] as two wires with pull-ups: the outside world and the chip can both pull them.
    Python runs only when something changes, so that long pauses cost little."""

    def __init__(self, dut):
        self.dut = dut
        self.a = 1
        self.oe = 0
        self.pulled = [0, 0]                  # times the chip started pulling each wire
        self.drove_high = 0
        cocotb.start_soon(self.watch())

    def apply(self):
        self.dut.uio_in.value = 0xFC | (self.a & ~self.oe & 1) | (~self.oe & 2)

    async def watch(self):
        while True:
            await ValueChange(self.dut.uio_oe)
            oe = int(self.dut.uio_oe.value) & 3
            self.drove_high += bool(oe & int(self.dut.uio_out.value))
            for i in (0, 1):
                self.pulled[i] += bool((oe & ~self.oe) >> i & 1)
            self.oe = oe
            self.apply()

    async def frame(self, word, bit, bits=8, msb_first=False, gap=1):
        order = range(bits - 1, -1, -1) if msb_first else range(bits)
        for level in [0] + [(word >> i) & 1 for i in order] + [1] * (1 + gap):
            self.a = level
            self.apply()
            await ClockCycles(self.dut.clk, bit)


async def power_up(dut):
    """Reset with P4 high: the detector starts by itself. The transmit-enable pin is low."""
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.ena.value = 1
    dut.uio_in.value = 0xFF
    dut.rst_n.value = 0
    host = Host(dut)
    host.other = START
    host.set_pins(sck=0, csn=1, mosi=0)
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    wires = Wires(dut)
    await ClockCycles(dut.clk, 50)
    return host, wires


async def learn(dut, wires, words, **frame):
    """Some traffic, then 19 ms of silence: with one wire busy, silence is what makes the detector decide (each pin's
    edge count stops at 255, short of the 500 that decide at once). P6 then says a receiver is loaded and running."""
    for word in words[:40]:
        await wires.frame(word, **frame)
    await ClockCycles(dut.clk, 1_150_000)
    assert (int(dut.uo_out.value) >> 3) & 1, "the detector never loaded a receiver"


async def report_uart(dut, got):
    """Collect what comes out of P5 (uo_out[2])."""
    while True:
        await ValueChange(dut.uo_out)
        if (int(dut.uo_out.value) >> 2) & 1:
            continue
        await ClockCycles(dut.clk, P5_BIT // 2)
        value = 0
        for i in range(8):
            await ClockCycles(dut.clk, P5_BIT)
            value |= ((int(dut.uo_out.value) >> 2) & 1) << i
        await ClockCycles(dut.clk, P5_BIT)
        got.append(value)


async def load_reply_transmitter(host):
    """uart_tx on engine 1, open drain on P12, 8 ticks of 8 clocks per bit (writing CTRL stops the P5 pass-through)."""
    await host.write(SEL, 1)
    await host.write(CTRL, 0)
    await host.load_program(1, "uart_tx")
    await host.write(PIN_LINE, 12)
    await host.write(PER_LO, 8)
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)


async def receive_on_p12(dut, bit=64):
    for _ in range(20000):
        await RisingEdge(dut.clk)
        if int(dut.uio_oe.value) & 2:
            break
    else:
        raise AssertionError("P12 was never pulled")
    await ClockCycles(dut.clk, bit // 2)
    value = 0
    for i in range(8):
        await ClockCycles(dut.clk, bit)
        value |= (0 if int(dut.uio_oe.value) & 2 else 1) << i
    return value


def set_enable(host, on):
    host.other = START | (TX_ENABLE if on else 0)
    host.set_pins(sck=0, csn=1, mosi=0)


WORDS = [(37 * i + 11) & 0xFF for i in range(240)]


@cocotb.test(skip=GATES)
async def test_detects_uart_and_gates_the_reply(dut):
    """921600 baud UART: recognised, passed on to P5, and P12 is pulled only with the enable pin and 31 good frames."""
    host, wires = await power_up(dut)
    await learn(dut, wires, WORDS, bit=65)
    assert await host.read(AUTO) == ON | LOADED | MATCHED      # a signature matched, but nothing has proved it yet
    assert await host.read(AUTO_ENTRY) == 8                     # the UART signature

    got = []
    listener = cocotb.start_soon(report_uart(dut, got))
    sent = [0x55, 0x01, 0x80, 0xC3]
    for word in sent:
        await wires.frame(word, bit=65)
    await ClockCycles(dut.clk, 12 * P5_BIT * (len(sent) + 1))
    assert got == sent, [hex(v) for v in got]
    listener.cancel()

    for word in WORDS[:40]:                                     # enough good frames in a row to be sure
        await wires.frame(word, bit=65)
    # known now; and bytes were lost, because 40 frames at 921600 baud do not fit through P5 at 115200
    assert await host.read(AUTO) == ON | LOADED | MATCHED | KNOWN | LOST
    await load_reply_transmitter(host)
    await host.write(TX, 0xA5)                                  # enable pin still low: the gate stays shut
    await ClockCycles(dut.clk, 3000)
    assert wires.pulled == [0, 0]

    set_enable(host, True)
    await ClockCycles(dut.clk, 8000)                            # the gate opens in a pause between frames
    value = await host.read(AUTO)
    assert value & ALLOWED, hex(value)
    receiver = cocotb.start_soon(receive_on_p12(dut))
    await host.write(TX, 0x5A)
    value = await receiver
    assert value == 0x5A, hex(value)
    await ClockCycles(dut.clk, 2000)

    set_enable(host, False)
    await ClockCycles(dut.clk, 10)
    before = list(wires.pulled)
    await host.write(TX, 0x00)
    await ClockCycles(dut.clk, 3000)
    assert wires.pulled == before
    assert wires.pulled[0] == 0 and wires.drove_high == 0       # never the sender's wire, never high


@cocotb.test(skip=GATES)
async def test_detects_made_up_protocol_and_never_sends(dut):
    """A protocol nobody defined (80 clocks a bit, MSB first): received as inferred, so the gate can never open."""
    host, wires = await power_up(dut)
    set_enable(host, False)
    frame = dict(bit=80, msb_first=True, gap=11)
    await learn(dut, wires, WORDS, **frame)
    assert await host.read(AUTO) == ON | LOADED

    got = []
    listener = cocotb.start_soon(report_uart(dut, got))
    sent = [0x55, 0x01, 0x42, 0x2A]
    for word in sent:
        await wires.frame(word, **frame)
    await ClockCycles(dut.clk, 12 * P5_BIT * (len(sent) + 1))
    # uart_rx programs take the first bit as the lowest; with no calibration byte this sender's bytes come out mirrored
    assert got == [int(format(v, "08b")[::-1], 2) for v in sent], [hex(v) for v in got]
    listener.cancel()

    for word in WORDS[:40]:
        await wires.frame(word, **frame)
    await load_reply_transmitter(host)
    set_enable(host, True)
    await host.write(TX, 0xA5)
    await ClockCycles(dut.clk, 4000)
    assert not await host.read(AUTO) & ALLOWED
    assert wires.pulled == [0, 0] and wires.drove_high == 0
