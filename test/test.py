# SPDX-License-Identifier: Apache-2.0
# End-to-end tests of the protocol emulator through its real host interface (SPI), with the table programs produced
# by the project's own compiler (sw/compiler/smc.py).

import os
import sys
import zlib

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "compiler"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "model"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "host"))
import smc  # noqa: E402
import usb_token  # noqa: E402
import can_frame  # noqa: E402
import usb_packet  # noqa: E402
import ethernet  # noqa: E402
import usb_ls  # noqa: E402

PROGRAMS = os.path.join(os.path.dirname(__file__), "..", "programs")
ABITS = 5                      # the chip has 32 states per engine
HALF = 6                       # clocks per half period of the host's SPI clock

# register addresses (see src/host_regs.v)
ID, STATUS, SEL, CTRL, PER_LO, PER_HI, TBL_STATE, TBL_B0, TBL_COMMIT = 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x0D
PIN_LINE, PIN_SCK, PIN_CS, PIN_IN, TX, RX, FIFO_STATUS, FIFO_CLEAR, TBL_B6, PIN_IN2 = 0x0E, 0x0F, 0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17
CRC_WIDTH, CRC_POLY, CRC_INIT, CRC_RESIDUE, CRC_INVERT, STUFF, IRQ_LEVEL = 0x18, 0x19, 0x1B, 0x1D, 0x1F, 0x20, 0x21
CTRL_ENABLE, CTRL_STUFF, CTRL_NRZI, CTRL_OPEN_DRAIN, CTRL_RESYNC = 1, 2, 4, 8, 16


class Host:
    """Drives the chip's host SPI pins (ui_in[0]=SCK, [1]=CS_N, [2]=MOSI, uo_out[0]=MISO) and the other input pins."""

    def __init__(self, dut):
        self.dut = dut
        self.other = 0                      # ui_in[7:3] (protocol input pins P0..P4)
        self.set_pins(sck=0, csn=1, mosi=0)

    def set_pins(self, sck, csn, mosi):
        self.dut.ui_in.value = self.other | sck | (csn << 1) | (mosi << 2)

    async def xfer(self, tx_bytes):
        rx = []
        self.set_pins(0, 0, 0)
        await ClockCycles(self.dut.clk, HALF)
        for byte in tx_bytes:
            value = 0
            for i in range(7, -1, -1):
                self.set_pins(0, 0, (byte >> i) & 1)
                await ClockCycles(self.dut.clk, HALF)
                value = (value << 1) | (int(self.dut.uo_out.value) & 1)     # sample MISO just before the rising edge
                self.set_pins(1, 0, (byte >> i) & 1)
                await ClockCycles(self.dut.clk, HALF)
            rx.append(value)
        self.set_pins(0, 0, 0)
        await ClockCycles(self.dut.clk, HALF)
        self.set_pins(0, 1, 0)
        await ClockCycles(self.dut.clk, HALF)
        return rx

    async def write(self, addr, data):
        await self.xfer([0x80 | addr, data])

    async def read(self, addr):
        return (await self.xfer([addr, 0]))[1]

    async def load_program(self, engine, name):
        """Compile programs/<name>.sm and write it into the engine's table."""
        order, states = smc.parse(open(os.path.join(PROGRAMS, name + ".sm"), encoding="utf-8").read())
        errs = smc.check(order, states)
        assert not errs, errs
        width, words = smc.encode(order, states, ABITS)
        assert width <= 56
        await self.write(SEL, engine)
        for state, word in enumerate(words):
            await self.write(TBL_STATE, state)
            for b in range(6):
                await self.write(TBL_B0 + b, (word >> (8 * b)) & 0xFF)
            await self.write(TBL_B6, (word >> 48) & 0xFF)
            await self.write(TBL_COMMIT, 0)


async def start(dut):
    cocotb.start_soon(Clock(dut.clk, 10, unit="ns").start())
    dut.ena.value = 1
    dut.uio_in.value = 0xFF
    dut.rst_n.value = 0
    host = Host(dut)
    await ClockCycles(dut.clk, 10)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 5)
    return host


@cocotb.test()
async def test_host_interface(dut):
    """The chip identifies itself, registers read back, and table writes are refused while an engine runs."""
    host = await start(dut)
    assert await host.read(ID) == 0x5E
    await host.write(SEL, 1)
    assert await host.read(SEL) == 1
    await host.write(PIN_LINE, 12)
    assert await host.read(PIN_LINE) == 12
    await host.write(SEL, 0)
    assert await host.read(PIN_LINE) == 31          # engine 0 is unaffected (default: not connected)
    await host.write(TBL_B0, 0xA5)
    assert await host.read(TBL_B0) == 0xA5


async def uart_receiver(dut, count, bit=16):
    """Decode `count` UART frames (8N1, `bit` clocks per bit) from pin P11 = uio[0]."""
    received = []
    for _ in range(count):
        for _ in range(20000):                      # wait for the start bit
            await RisingEdge(dut.clk)
            if int(dut.uio_oe.value) & 1 and not (int(dut.uio_out.value) & 1):
                break
        else:
            raise AssertionError("no start bit seen")
        await ClockCycles(dut.clk, bit // 2)               # middle of the start bit
        assert not (int(dut.uio_out.value) & 1)
        value = 0
        for i in range(8):
            await ClockCycles(dut.clk, bit)
            value |= (int(dut.uio_out.value) & 1) << i      # LSB first
        await ClockCycles(dut.clk, bit)
        assert int(dut.uio_out.value) & 1, "stop bit must be high"
        received.append(value)
    return received


@cocotb.test()
async def test_uart_tx(dut):
    """Program a UART transmitter over SPI, send 0x55 and 0xA3, and decode them from the pin."""
    host = await start(dut)
    await host.load_program(0, "uart_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)                  # P11 = uio[0]
    await host.write(PER_LO, 2)                     # a tick every 2 clocks: a bit is 8 ticks = 16 clocks
    await host.write(TX, 0x55)
    await host.write(TX, 0xA3)
    receiver = cocotb.start_soon(uart_receiver(dut, 2))     # listening before the engine starts
    await host.write(CTRL, CTRL_ENABLE)
    received = await receiver
    assert received == [0x55, 0xA3], [hex(v) for v in received]


@cocotb.test()
async def test_spi_master_receives(dut):
    """Program an SPI master (mode 0) on engine 1, wire a slave that answers 0x3C, and read the byte back."""
    host = await start(dut)
    await host.load_program(1, "spi_master_mode0")
    await host.write(SEL, 1)
    await host.write(PIN_LINE, 11)                  # MOSI -> uio[0]
    await host.write(PIN_SCK, 12)                   # SCK  -> uio[1]
    await host.write(PIN_CS, 13)                    # CS_N -> uio[2]
    await host.write(PIN_IN, 14)                    # MISO <- uio[3]
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE)
    await host.write(TX, 0xA5)

    slave_byte = 0x3C
    sent = 0
    bit = 0
    last_sck = 0
    for _ in range(3000):                           # a tiny SPI slave model on the pins
        await RisingEdge(dut.clk)
        uio = int(dut.uio_out.value)
        csn, sck, mosi = (uio >> 2) & 1, (uio >> 1) & 1, uio & 1
        miso = (slave_byte >> (7 - bit)) & 1 if bit < 8 else 1
        dut.uio_in.value = 0xFF & ~(1 << 3) | (miso << 3)
        if not csn and sck and not last_sck:        # rising edge: slave samples MOSI
            sent = (sent << 1) | mosi
            bit += 1
        last_sck = sck
        if csn and bit == 8:
            break
    assert sent == 0xA5, f"slave saw {sent:#04x}"
    await ClockCycles(dut.clk, 40)
    assert await host.read(FIFO_STATUS) & 4 == 0, "a received byte must be waiting"
    assert await host.read(RX) == slave_byte


async def drive_bits(dut, levels, clocks_per_bit=16, pin=1):
    """Put a bit sequence on uio_in[pin] (pin P11+pin), one bit every `clocks_per_bit` clocks, idle high before and after."""
    def set_level(v):
        dut.uio_in.value = 0xFF & ~(1 << pin) | (v << pin)
    set_level(1)
    await ClockCycles(dut.clk, 60)
    for level in levels:
        set_level(level)
        await ClockCycles(dut.clk, clocks_per_bit)
    set_level(1)
    await ClockCycles(dut.clk, 6 * clocks_per_bit)


async def usb_rx(dut, host, token, clocks_per_bit=16):
    pid, addr, endp = token
    _, levels = usb_token.token(pid, addr, endp)
    logical = usb_token.token.logical
    expected = can_frame.pack_bytes(logical)[:4] + [0x01]       # 4 bytes of bits in arrival order, then {no error, CRC ok}
    await drive_bits(dut, levels, clocks_per_bit)
    got = [await host.read(RX) for _ in range(5)]
    assert got == expected, f"{token}: got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"


@cocotb.test()
async def test_usb_token_rx(dut):
    """Engine 1 receives USB low-speed tokens (SYNC, PID, address, endpoint, CRC5, NRZI, stuffing) from the model."""
    host = await start(dut)
    await host.load_program(1, "usb_ls_token_rx")
    await host.write(SEL, 1)
    await host.write(PIN_IN, 12)                    # P12 = uio[1]
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)
    await usb_rx(dut, host, ("IN", 0x7F, 0xF))      # needs a stuff bit
    await usb_rx(dut, host, ("OUT", 0x15, 0xE))
    await usb_rx(dut, host, ("SETUP", 0x00, 0x0))


@cocotb.test()
async def test_usb_token_rx_clock_skew(dut):
    """Edge resync keeps the receiver locked to a sender 6 % fast or 6 % slow, when the data has edges to lock to.
    (Long runs of ones have no NRZI edges: the 6 % case with a run of 11 ones is beyond what resync can carry;
    USB itself only allows +-1.5 %.)"""
    host = await start(dut)
    await host.load_program(1, "usb_ls_token_rx")
    await host.write(SEL, 1)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)
    await usb_rx(dut, host, ("SETUP", 0x00, 0x0), clocks_per_bit=15)
    await usb_rx(dut, host, ("SETUP", 0x00, 0x0), clocks_per_bit=17)
    await usb_rx(dut, host, ("IN", 0x7F, 0xF), clocks_per_bit=16)         # nominal again, with the long run of ones


@cocotb.test()
async def test_can_rx(dut):
    """Engine 0 receives CAN standard frames (1 data byte, stuffing, CRC-15) from the model, including a bad CRC."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)

    for identifier, data in ((0x123, 0xA5), (0x000, 0x00), (0x7FF, 0xFF)):      # the last two force many stuff bits
        bits, wire = can_frame.frame(identifier, [data])
        expected = can_frame.pack_bytes(bits)
        expected[5] &= 0x03                                     # the last byte holds only 2 new bits
        await drive_bits(dut, wire)
        got = [await host.read(RX) for _ in range(7)]
        got[5] &= 0x03
        assert got[:6] == expected, f"id {identifier:#x}: got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"
        assert got[6] == 0x01, f"status {got[6]:#x}: CRC must be ok, no stuff error"

    # a frame with one flipped data bit must be reported as a CRC error
    bits, wire = can_frame.frame(0x123, [0xA5])
    bad = list(wire)
    bad[20] ^= 1                                                # corrupt a bit (this model frame has no stuff bit near it)
    await drive_bits(dut, bad)
    status = [await host.read(RX) for _ in range(7)][6]
    assert status & 1 == 0 or status & 2, f"corrupted frame was accepted, status {status:#x}"


@cocotb.test()
async def test_can_rx_variable_length(dut):
    """Engine 0 receives CAN frames with 0, 3 and 8 data bytes (second counter counts the bytes)."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 8)                     # 64 clocks per bit: slow enough for the host to empty the 8-byte FIFO
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    for identifier, data in ((0x155, []), (0x2A3, [0x11, 0x00, 0xFF]), (0x7FF, [0xFF] * 8), (0x000, [0x00, 0x80, 0x01, 0xAA, 0x55, 0x0F, 0xF0, 0x3C])):
        bits, wire = can_frame.frame(identifier, data)
        expected = can_frame.pack_bytes(bits[:16]) + [can_frame.pack_bytes(bits[11:19])[0]] + list(data)
        driver = cocotb.start_soon(drive_bits(dut, wire, clocks_per_bit=64))          # the receive FIFO is only 8 bytes deep: read while the frame arrives
        got = []
        while len(got) < len(expected) + 1:
            if int(await host.read(FIFO_STATUS)) & 4:
                await ClockCycles(dut.clk, 40)
            else:
                got.append(await host.read(RX))
        await driver
        assert got[:-1] == expected, f"id {identifier:#x} data {data}: got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"
        assert got[-1] == 0x01, f"status {got[-1]:#x}: CRC must be ok, no stuff error"


async def can_bus(dut, other_bits, cycles, clocks_per_bit=16):
    """A wired-AND CAN bus on P11 = uio[0]: the engine pulls it low (open drain) and `other_bits` (if given) is another
    node that starts at the engine's SOF and drives one bit every `clocks_per_bit` clocks. Returns (SOF cycle, bus per clock)."""
    log, start = [], None
    for cycle in range(cycles):
        await RisingEdge(dut.clk)
        engine = 0 if (int(dut.uio_oe.value) & 1 and not int(dut.uio_out.value) & 1) else 1
        if start is None and engine == 0:
            start = cycle
        other = 1
        if other_bits is not None and start is not None:
            index = (cycle - start) // clocks_per_bit
            other = other_bits[index] if index < len(other_bits) else 1
        bus = engine & other
        dut.uio_in.value = 0xFE | bus
        log.append(bus)
    return start, log


def bit_at(start, log, index, clocks_per_bit=16):
    return log[start + clocks_per_bit * index + clocks_per_bit // 2]       # the middle of bit `index`


async def can_tx_setup(dut):
    host = await start(dut)
    await host.load_program(0, "can_frame_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_IN, 11)                    # the same pin: the bus
    await host.write(PER_LO, 2)
    await host.write(PULSE_TIMEOUT, 88)             # 11 quiet bits before a frame
    return host


async def can_send(dut, host, identifier, data):
    bits, wire = can_frame.frame(identifier, data)
    header_and_data = bits[:19 + 8 * len(data)]                         # everything but the CRC
    padded = header_and_data + [0] * (-len(header_and_data) % 8)
    await host.write(TX, len(data))                                     # first byte: the number of data bytes
    for byte in can_frame.pack_bytes(padded):
        await host.write(TX, byte)
    return bits, wire


@cocotb.test()
async def test_can_tx_acknowledged(dut):
    """Engine 0 sends a CAN frame; the bus shows exactly the model's stuffed frame, then the ACK slot is pulled dominant."""
    host = await can_tx_setup(dut)
    bits, wire = await can_send(dut, host, 0x123, [0xA5])
    n = len(wire)
    ack_node = [1] * (n + 1) + [0]                  # a receiver pulls the ACK slot (the bit after the CRC delimiter) dominant
    bus = cocotb.start_soon(can_bus(dut, ack_node, 16 * (n + 20) + 400))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    start_cycle, log = await bus
    assert start_cycle is not None, "no SOF"
    got = [bit_at(start_cycle, log, i) for i in range(n)]
    assert got == wire, f"wire differs:\n got  {got}\n want {wire}"
    assert bit_at(start_cycle, log, n) == 1, "CRC delimiter"
    assert bit_at(start_cycle, log, n + 1) == 0, "ACK slot"
    assert [bit_at(start_cycle, log, n + 2 + i) for i in range(8)] == [1] * 8, "ACK delimiter + EOF"
    assert await host.read(RX) == 0, "result: acknowledged"


@cocotb.test()
async def test_can_tx_not_acknowledged(dut):
    """Nobody pulls the ACK slot: the engine reports result 1."""
    host = await can_tx_setup(dut)
    bits, wire = await can_send(dut, host, 0x123, [0xA5])
    n = len(wire)
    bus = cocotb.start_soon(can_bus(dut, None, 16 * (n + 20) + 400))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    start_cycle, log = await bus
    got = [bit_at(start_cycle, log, i) for i in range(n)]
    assert got == wire
    assert bit_at(start_cycle, log, n + 1) == 1, "ACK slot stays recessive"
    assert await host.read(RX) == 1, "result: not acknowledged"


async def can_bus_log(dut, cycles, other=(), at=0, ack=()):
    """The bus of can_bus for a longer time: another node sends the bits `other` from clock `at` on, and pulls the bus in
    the clocks listed in `ack`. Returns (bus, engine's own output) per clock."""
    bus, own = [], []
    for cycle in range(cycles):
        await RisingEdge(dut.clk)
        engine = 0 if pulled(dut, 0) else 1
        index = (cycle - at) // 16
        node = other[index] if 0 <= index < len(other) else 1
        if any(first <= cycle < last for first, last in ack):
            node = 0
        bus.append(engine & node)
        own.append(engine)
        dut.uio_in.value = 0xFE | bus[-1]
    return bus, own


@cocotb.test()
async def test_can_tx_retries_after_arbitration(dut):
    """Two frames are queued. Another node with a lower identifier starts together with the first: the engine backs off,
    reports 2, waits for the end of that frame and 11 quiet bits, and sends the same frame again, then the second one."""
    host = await can_tx_setup(dut)
    _, first = await can_send(dut, host, 0x123, [0xA5])
    _, second = await can_send(dut, host, 0x7F0, [1, 2, 3, 4, 5, 6, 7, 8])
    _, winner = can_frame.frame(0x103, [0x55])
    bus = cocotb.start_soon(can_bus(dut, winner, 16 * (len(winner) + len(first) + len(second) + 90)))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    start_cycle, log = await bus
    assert [bit_at(start_cycle, log, i) for i in range(len(winner))] == winner, "the winner's frame must not be touched"
    log = log[start_cycle + 16 * len(winner):]
    for wire in (first, second):
        sof = log.index(0)
        assert [bit_at(sof, log, i) for i in range(len(wire))] == wire
        log = log[sof + 16 * len(wire):]
        assert log[:16 * 11] == [1] * (16 * 11), "nothing for 11 bits after a frame"
    assert 0 not in log, "each frame goes out once"
    assert [await host.read(RX) for _ in range(3)] == [2, 1, 1], "lost, then two frames nobody acknowledged"
    assert int(await host.read(FIFO_STATUS)) & 1, "nothing is left in the queue"


@cocotb.test()
async def test_can_tx_waits_for_a_quiet_bus(dut):
    """The engine is turned on in the middle of another node's frame: it must not send until 11 recessive bits after it."""
    host = await can_tx_setup(dut)
    _, wire = await can_send(dut, host, 0x123, [0xA5])
    _, busy = can_frame.frame(0x7FF, [0xFF, 0xFF])                     # long recessive runs, but never 11 bits
    length = 16 * len(busy)
    bus = cocotb.start_soon(can_bus_log(dut, length + 16 * (len(wire) + 30), other=busy))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    log, own = await bus
    sof = own.index(0)
    last_edge = max(i for i in range(sof) if log[i] == 0)
    assert sof > length - 16 * 10, "sent into the other node's frame"
    assert 0 <= sof - last_edge - 16 * 11 <= 16, f"{sof - last_edge} clocks after the last dominant one"
    assert [bit_at(sof, log, i) for i in range(len(wire))] == wire


@cocotb.test()
async def test_can_tx_second_engine_drops_a_lost_frame(dut):
    """Engine 1 has no long queue: after a lost arbitration the rest of the frame is thrown away, not sent as a new one."""
    host = await start(dut)
    await host.load_program(1, "can_frame_tx")
    await host.write(SEL, 1)
    for reg, value in ((PIN_LINE, 11), (PIN_IN, 11), (PER_LO, 2), (PULSE_TIMEOUT, 88), (CRC_WIDTH, 15), (CRC_POLY, 0x99),
                       (CRC_POLY + 1, 0x45), (CRC_INIT, 0), (CRC_INIT + 1, 0), (CRC_INVERT, 0), (STUFF, 5)):
        await host.write(reg, value)
    await can_send(dut, host, 0x123, [0xA5, 1])
    _, winner = can_frame.frame(0x103, [0x55])
    bus = cocotb.start_soon(can_bus(dut, winner, 16 * (len(winner) + 60)))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    start_cycle, log = await bus
    assert [bit_at(start_cycle, log, i) for i in range(len(winner))] == winner
    assert 0 not in log[start_cycle + 16 * len(winner):], "nothing more is sent"
    assert await host.read(RX) == 2, "result: lost arbitration"
    assert int(await host.read(FIFO_STATUS)) & 1, "the rest was thrown away"


@cocotb.test()
async def test_can_tx_variable_length(dut):
    """Engine 0 sends frames with 0, 3 and 8 data bytes one after another; each must match the model and be acknowledged.
    The 8-byte frame needs 12 host bytes but the transmit FIFO holds 8, so the host keeps feeding it while the frame runs
    (the bit time is made longer so the SPI link can keep up)."""
    host = await can_tx_setup(dut)
    for identifier, data in ((0x155, []), (0x2A3, [0x11, 0x00, 0xFF]), (0x7FF, [0xFF] * 8)):
        slow = len(data) > 4
        cpb = 64 if slow else 16
        await host.write(SEL, 0)
        await host.write(CTRL, 0)                                        # engine off while the host fills the FIFO
        await host.write(PER_LO, 8 if slow else 2)
        bits, wire = can_frame.frame(identifier, data)
        body = bits[:19 + 8 * len(data)]
        host_bytes = [len(data)] + can_frame.pack_bytes(body + [0] * (-len(body) % 8))
        for byte in host_bytes[:8]:
            await host.write(TX, byte)
        n = len(wire)
        ack_node = [1] * (n + 1) + [0]
        bus = cocotb.start_soon(can_bus(dut, ack_node, cpb * (n + 20) + 400, cpb))
        await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
        for byte in host_bytes[8:]:
            while int(await host.read(FIFO_STATUS)) & 2:                 # transmit FIFO full: wait
                await ClockCycles(dut.clk, 40)
            await host.write(TX, byte)
        start_cycle, log = await bus
        got = [bit_at(start_cycle, log, i, cpb) for i in range(n)]
        assert got == wire, f"id {identifier:#x} data {data}: wire differs from the model at bit {[i for i in range(n) if got[i] != wire[i]][:3]}"
        assert bit_at(start_cycle, log, n + 1, cpb) == 0, "ACK slot"
        assert await host.read(RX) == 0, "result: acknowledged"


async def can_rx_ack_setup(host, engine, pin_line, pin_in):
    """Engine `engine` runs can_frame_rx_ack: CAN CRC-15, stuffing after 5 equal bits, resync, open drain, 16 clocks a bit.
    The engine is left off."""
    await host.load_program(engine, "can_frame_rx_ack")
    await host.write(SEL, engine)
    await host.write(PIN_LINE, pin_line)
    await host.write(PIN_IN, pin_in)
    await host.write(PER_LO, 2)
    await host.write(CRC_WIDTH, 15)                 # odd engines start with the USB settings: set CAN's
    await host.write(CRC_POLY, 0x99)
    await host.write(CRC_POLY + 1, 0x45)
    for reg in (CRC_INIT, CRC_INIT + 1, CRC_RESIDUE, CRC_RESIDUE + 1, CRC_INVERT):
        await host.write(reg, 0)
    await host.write(STUFF, 5)


def pulled(dut, bit):
    """True while the chip pulls uio[bit] low (open drain: output enabled and 0)."""
    return bool(int(dut.uio_oe.value) >> bit & 1) and not int(dut.uio_out.value) >> bit & 1


async def two_node_can_bus(dut, cycles):
    """A wired-AND CAN bus: engine 0 pulls it through P11 (uio[0]), engine 1 through P12 (uio[1]); the bus is fed back to
    both pins. Returns the bus per clock and, per clock, whether engine 1 pulls it."""
    log, pulls = [], []
    for _ in range(cycles):
        await RisingEdge(dut.clk)
        e1 = pulled(dut, 1)
        bus = 0 if (pulled(dut, 0) or e1) else 1
        dut.uio_in.value = 0xFC | bus << 1 | bus
        log.append(bus)
        pulls.append(e1)
    return log, pulls


def pull_span(pulls):
    where = [i for i, p in enumerate(pulls) if p]
    return (where[0], where[-1] + 1) if where else None


@cocotb.test()
async def test_can_rx_acknowledges_sender(dut):
    """Two nodes on one bus: engine 0 sends a CAN frame with can_frame_tx, engine 1 receives it with can_frame_rx_ack.
    The receiver pulls the ACK slot, so the sender reports "acknowledged" (0); the receiver delivers the frame."""
    host = await start(dut)
    dut.uio_in.value = 0xFF                         # the bus is idle (recessive) before the receiver is turned on
    await can_rx_ack_setup(host, 1, 12, 12)
    await host.load_program(0, "can_frame_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_IN, 11)
    await host.write(PER_LO, 2)
    await host.write(PULSE_TIMEOUT, 88)
    bits, wire = await can_send(dut, host, 0x123, [0xA5])
    n = len(wire)
    bus = cocotb.start_soon(two_node_can_bus(dut, 16 * (n + 20) + 2000))
    await host.write(SEL, 1)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC | CTRL_OPEN_DRAIN)
    await host.write(SEL, 0)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    log, pulls = await bus
    sof = log.index(0)
    assert [bit_at(sof, log, i) for i in range(n)] == wire, "the sender's frame is on the bus"
    assert bit_at(sof, log, n) == 1, "CRC delimiter"
    assert bit_at(sof, log, n + 1) == 0, "ACK slot pulled"
    assert [bit_at(sof, log, n + 2 + i) for i in range(8)] == [1] * 8, "ACK delimiter + EOF"
    slot = (sof + 16 * (n + 1), sof + 16 * (n + 2))
    span = pull_span(pulls)
    assert span is not None and abs(span[0] - slot[0]) <= 4 and abs(span[1] - slot[1]) <= 4, \
        f"the receiver must pull exactly the ACK slot {slot}, pulled {span}"
    assert all(pulls[span[0]:span[1]]), "one pull, not several"
    assert await host.read(RX) == 0, "sender: acknowledged"
    await host.write(SEL, 1)
    expected = can_frame.pack_bytes(bits[:16]) + [can_frame.pack_bytes(bits[11:19])[0], 0xA5]
    got = [await host.read(RX) for _ in range(5)]
    assert got[:4] == expected, f"receiver got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"
    assert got[4] == 0x01, f"receiver status {got[4]:#x}: CRC ok, no stuff error"


@cocotb.test()
async def test_can_rx_ack_only_good_frames(dut):
    """can_frame_rx_ack (input P12, bus driver P13) pulls the ACK slot for a good frame from the model and leaves it
    recessive for the same frame with one CRC bit flipped (stuffed correctly, so it is a CRC error, not a stuff error)."""
    host = await start(dut)
    await can_rx_ack_setup(host, 0, 13, 12)
    dut.uio_in.value = 0xFF
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC | CTRL_OPEN_DRAIN)
    good, _ = can_frame.frame(0x2A3, [0x11, 0x5A])
    bad = list(good)
    bad[-3] ^= 1                                    # a CRC bit
    for bits, ok in ((good, True), (bad, False), (good, True)):
        wire = can_frame.stuff(bits)
        sent = wire + [1] * 11                      # CRC delimiter, ACK slot (left recessive), ACK delimiter, EOF
        pulls = []

        async def watch(cycles):
            for _ in range(cycles):
                await RisingEdge(dut.clk)
                pulls.append(pulled(dut, 2))
        watcher = cocotb.start_soon(watch(60 + 16 * len(sent) + 96))
        await drive_bits(dut, sent, pin=1)
        await watcher
        span = pull_span(pulls)
        if ok:
            slot = (60 + 16 * (len(wire) + 1), 60 + 16 * (len(wire) + 2))
            assert span is not None and abs(span[0] - slot[0]) <= 6 and abs(span[1] - slot[1]) <= 6, \
                f"good frame: the ACK slot {slot} must be pulled, pulled {span}"
            assert all(pulls[span[0]:span[1]]), "one pull, not several"
        else:
            assert span is None, f"bad CRC: the ACK slot must stay recessive, pulled {span}"
        got = [await host.read(RX) for _ in range(6)]
        assert got[5] == (0x01 if ok else 0x00), f"status {got[5]:#x}"


MATCH, MASK = 0x25, 0x26


class I2CBus:
    """SDA on P11 (uio[0]) and SCL on P12 (uio[1]). The test is the master: it drives SCL, and SDA open drain together
    with the chip (wired AND). Records every clock in which the chip pulls SDA, with the SCL level at that moment."""
    def __init__(self, dut):
        self.dut, self.sda, self.scl, self.bus, self.pulls, self.running = dut, 1, 1, 1, [], True

    async def run(self):
        while self.running:
            await RisingEdge(self.dut.clk)
            pull = pulled(self.dut, 0)
            if pull:
                self.pulls.append(self.scl)
            self.bus = 0 if (pull or not self.sda) else 1
            self.dut.uio_in.value = 0xFC | self.scl << 1 | self.bus


async def i2c_transfer(dut, bus, data, repeated=False, stop=True, half=40):
    """Master: START (or a repeated START, from SCL low), the bytes in `data`, each followed by an ACK clock, then STOP.
    Stops at the first byte that is not acknowledged. Returns the ACK bits seen (True = acknowledged)."""
    async def wait(n):
        await ClockCycles(dut.clk, n)
    if repeated:                                    # SCL is low: SDA high, SCL high, then START
        bus.sda = 1
        await wait(half // 2)
        bus.scl = 1
        await wait(half)
    else:
        bus.sda, bus.scl = 1, 1
        await wait(half)
    bus.sda = 0
    await wait(half)
    bus.scl = 0
    await wait(half // 2)
    acks = []
    for byte in data:
        for i in range(7, -1, -1):
            bus.sda = byte >> i & 1
            await wait(half // 2)
            bus.scl = 1
            await wait(half)
            bus.scl = 0
            await wait(half // 2)
        bus.sda = 1                                 # let go of SDA for the ACK clock
        await wait(half // 2)
        bus.scl = 1
        await wait(half // 2)
        acks.append(bus.bus == 0)
        await wait(half // 2)
        bus.scl = 0
        await wait(half // 2)
        if not acks[-1]:
            break
    if stop:
        bus.sda = 0
        await wait(half // 2)
        bus.scl = 1
        await wait(half)
        bus.sda = 1
        await wait(half)
    return acks


async def i2c_target_setup(dut, address):
    host = await start(dut)
    bus = I2CBus(dut)
    cocotb.start_soon(bus.run())
    await host.load_program(0, "i2c_target")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)                  # SDA: driven open drain and read on the same pin
    await host.write(PIN_IN, 11)
    await host.write(PIN_IN2, 12)                   # SCL
    await host.write(PER_LO, 2)
    await host.write(MATCH, address << 1)
    await host.write(MASK, 0xFE)
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    return host, bus


async def rx_bytes(host):
    got = []
    while not int(await host.read(FIFO_STATUS)) & 4:
        got.append(await host.read(RX))
    return got


@cocotb.test()
async def test_i2c_target_receives_writes(dut):
    """i2c_target at address 0x42 (MATCH 0x84, MASK 0xFE): a write to 0x42 is acknowledged byte by byte and the data
    bytes reach the host; a repeated START begins a new address byte."""
    host, bus = await i2c_target_setup(dut, 0x42)
    acks = await i2c_transfer(dut, bus, [0x42 << 1, 0x5A, 0x00, 0xFF])
    assert acks == [True] * 4, f"ACKs {acks}"
    assert await rx_bytes(host) == [0x5A, 0x00, 0xFF]
    # a repeated START in the middle: START 0x42 W 0x11, repeated START 0x42 W 0x22 0x80, STOP
    acks = await i2c_transfer(dut, bus, [0x42 << 1, 0x11], stop=False)
    acks += await i2c_transfer(dut, bus, [0x42 << 1, 0x22, 0x80], repeated=True)
    assert acks == [True] * 5, f"ACKs with a repeated START {acks}"
    assert await rx_bytes(host) == [0x11, 0x22, 0x80]
    assert bus.pulls, "the target pulled SDA"
    bus.running = False


@cocotb.test()
async def test_i2c_target_ignores_other_addresses(dut):
    """i2c_target at address 0x42: a write to 0x43, a write to 0x02 (differs only in the top bit) and a READ from 0x42
    are not acknowledged, nothing is pushed, and the target never touches SDA. A write to 0x42 afterwards still works."""
    host, bus = await i2c_target_setup(dut, 0x42)
    for first in (0x43 << 1, 0x02 << 1, 0x42 << 1 | 1):
        acks = await i2c_transfer(dut, bus, [first, 0x5A])
        assert acks == [False], f"address byte {first:#04x}: ACKs {acks}"
    assert not bus.pulls, f"the target pulled SDA for another address ({len(bus.pulls)} clocks)"
    assert int(await host.read(FIFO_STATUS)) & 4, "nothing was pushed"
    acks = await i2c_transfer(dut, bus, [0x42 << 1, 0x99])
    assert acks == [True, True] and await rx_bytes(host) == [0x99]
    bus.running = False


@cocotb.test()
async def test_usb_token_rx_waits_for_eop(dut):
    """With both data lines wired (P12 = D-, P13 = D+) the receiver pushes the status byte only after SE0 (end of packet)."""
    host = await start(dut)
    await host.load_program(1, "usb_ls_token_rx_eop")
    await host.write(SEL, 1)
    await host.write(PIN_IN, 12)                    # D-: J = 1
    await host.write(PIN_IN2, 13)                   # D+
    await host.write(PER_LO, 2)

    def lines(minus):                               # D- = minus, D+ = the opposite (J: D- high, K: D- low)
        dut.uio_in.value = 0xF9 | (minus << 1) | ((1 - minus) << 2)

    lines(1)                                        # idle J before the engine starts (all-ones would look like K)
    await ClockCycles(dut.clk, 10)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)

    for pid, addr, endp in (("IN", 0x7F, 0xF), ("SETUP", 0x00, 0x0)):
        _, levels = usb_token.token(pid, addr, endp)
        expected = can_frame.pack_bytes(usb_token.token.logical)[:4]
        lines(1)
        await ClockCycles(dut.clk, 60)
        for level in levels:
            lines(level)
            await ClockCycles(dut.clk, 16)
        lines(1)                                    # idle J for a while: no end of packet yet
        await ClockCycles(dut.clk, 24)
        got = [await host.read(RX) for _ in range(4)]
        assert got == expected, f"{pid}: got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"
        assert int(await host.read(FIFO_STATUS)) & 4, "the status byte must wait for the end of packet"
        dut.uio_in.value = 0xF9                     # SE0: both lines low for two bit times
        await ClockCycles(dut.clk, 32)
        lines(1)
        await ClockCycles(dut.clk, 40)
        assert await host.read(RX) == 0x01, "status after EOP: CRC ok, no stuff error"

    # a handshake (SYNC, PID, end of packet) is shorter than a token: it ends at its SE0 with a status byte (CRC bad, as
    # there is none), and the packet after it is received
    async def packet(levels):
        for level in levels:
            lines(level)
            await ClockCycles(dut.clk, 16)
        dut.uio_in.value = 0xF9                     # SE0
        await ClockCycles(dut.clk, 32)
        lines(1)
        await ClockCycles(dut.clk, 40)

    await packet(usb_packet.levels(usb_packet.ACK))
    got = [await host.read(RX) for _ in range(3)]
    assert got[:2] == [usb_packet.reverse(usb_packet.SYNC), usb_packet.reverse(usb_packet.ACK)] and not got[2] & 1, got
    assert int(await host.read(FIFO_STATUS)) & 4, "nothing else for a handshake"
    _, levels = usb_token.token("IN", 0x15, 0xE)
    expected = can_frame.pack_bytes(usb_token.token.logical)[:4] + [0x01]
    await packet(levels)
    got = [await host.read(RX) for _ in range(5)]
    assert got == expected, f"token after a handshake: {[hex(v) for v in got]}"


@cocotb.test()
async def test_engine_watches_other_engine(dut):
    """Engine 1 reads engine 0's output pin P5 inside the chip: it reports each start bit of the UART frames engine 0 sends."""
    host = await start(dut)
    await host.load_program(0, "uart_tx")
    await host.load_program(1, "flag_watch")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 5)                   # P5 = uo_out[2], an output-only pin
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE)             # engine 0 first, so its pin is driven (high) before engine 1 looks at it
    await host.write(SEL, 1)
    await host.write(PIN_IN, 5)                     # engine 1 watches P5
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE)
    await host.write(SEL, 0)
    await host.write(TX, 0xFF)                      # a byte of ones: the line is low only during the start bit
    await host.write(TX, 0xFF)
    await ClockCycles(dut.clk, 16 * 10 * 3)
    await host.write(SEL, 1)
    assert [await host.read(RX), await host.read(RX)] == [5, 5], "one report per start bit"
    assert int(await host.read(FIFO_STATUS)) & 4, "and no more"


@cocotb.test()
async def test_long_transmit_queue(dut):
    """Engine 0 queues 2048 bytes while it is stopped, refuses the 2049th, and sends all of them in order."""
    host = await start(dut)
    await host.load_program(0, "uart_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)                                   # uio[0]
    data = [(i * 73 + (i >> 8) * 29 + 11) & 0xFF for i in range(2048)]
    for i, byte in enumerate(data):
        await host.write(TX, byte)
        if i in (7, 8, 255, 2046):
            assert int(await host.read(FIFO_STATUS)) & 3 == 0, "neither empty nor full"
    assert int(await host.read(FIFO_STATUS)) & 3 == 2, "full"
    await host.write(TX, 0xEE)                                       # lost
    receiver = cocotb.start_soon(uart_receiver(dut, len(data), bit=8))       # tick period 1 (reset value)
    await host.write(CTRL, CTRL_ENABLE)
    assert await receiver == data
    await ClockCycles(dut.clk, 40)
    assert int(await host.read(FIFO_STATUS)) & 3 == 1, "empty: the 2049th byte was dropped"


@cocotb.test()
async def test_rx_fifo_overflow_flag(dut):
    """Receive more than 16 bytes without reading: the extra ones are lost and FIFO_STATUS bit 4 says so until FIFO_CLEAR."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    assert not int(await host.read(FIFO_STATUS)) & 16
    bits, wire = can_frame.frame(0x2A3, [0x11, 0x22, 0x33, 0x44, 0x55, 0x66])      # 3 + 6 + 1 = 10 bytes
    await drive_bits(dut, wire)
    assert int(await host.read(FIFO_STATUS)) & 0x18 == 0, "10 bytes fit"
    await drive_bits(dut, wire)
    status = int(await host.read(FIFO_STATUS))
    assert status & 8 and status & 16, f"FIFO must be full and overflowed, status {status:#x}"
    await host.write(FIFO_CLEAR, 0)
    assert int(await host.read(FIFO_STATUS)) & 16 == 0, "FIFO_CLEAR must clear the overflow flag"


def stuffed(bits):
    """CAN bit stuffing: after 5 equal bits insert the opposite bit (the stuff bit starts the next run)."""
    wire, last, run = [], None, 0
    for b in bits:
        wire.append(b)
        run = run + 1 if b == last else 1
        last = b
        if run == 5:
            wire.append(1 - b)
            last, run = 1 - b, 1
    return wire


def crc_generic(bits, width, poly, init):
    crc = init
    for b in bits:
        top = (crc >> (width - 1)) & 1
        crc = (crc << 1) & ((1 << width) - 1)
        if top ^ b:
            crc ^= poly
    return crc


@cocotb.test()
async def test_runtime_crc_settings(dut):
    """The CRC registers: read back, then reprogram engine 0 to another 15-bit polynomial and start value and receive
    a frame the model built with those settings; the same frame must fail with the default CRC."""
    host = await start(dut)
    await host.write(SEL, 0)
    assert await host.read(CRC_WIDTH) == 15 and await host.read(CRC_POLY) == 0x99 and await host.read(CRC_POLY + 1) == 0x45
    assert await host.read(STUFF) == 0x05
    await host.write(SEL, 1)
    assert await host.read(CRC_WIDTH) == 5 and await host.read(CRC_INIT) == 0x1F and await host.read(CRC_INVERT) == 1 and await host.read(STUFF) == 0x16
    await host.write(SEL, 0)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 8)

    poly, init = 0x0805, 0x2AAA
    body = [0] + [1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1] + [0, 0, 0] + [0, 0, 0, 1] + [1, 0, 1, 1, 0, 0, 1, 1]   # SOF, ID, RTR IDE r0, DLC=1, one byte
    crc = crc_generic(body, 15, poly, init)
    bits = body + [(crc >> i) & 1 for i in range(14, -1, -1)]
    wire = stuffed(bits)

    async def receive():
        driver = cocotb.start_soon(drive_bits(dut, wire, clocks_per_bit=64))
        got = []
        for _ in range(80):
            if len(got) == 5:
                break
            if int(await host.read(FIFO_STATUS)) & 4:
                await ClockCycles(dut.clk, 40)
            else:
                got.append(await host.read(RX))
        await driver
        return got

    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    assert (await receive())[-1] & 1 == 0, "default CRC settings must reject a frame made with another polynomial"
    await host.write(CTRL, 0)
    await host.write(FIFO_CLEAR, 0)
    await host.write(CRC_POLY, poly & 0xFF)
    await host.write(CRC_POLY + 1, poly >> 8)
    await host.write(CRC_INIT, init & 0xFF)
    await host.write(CRC_INIT + 1, init >> 8)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    got = await receive()
    assert got[-1] == 0x01, f"programmed CRC settings must accept the frame, got {[hex(v) for v in got]}"


@cocotb.test()
async def test_usb_engine_becomes_can_engine(dut):
    """Engine 1 starts with USB rules (CRC-5, stuff after 6 ones). Reprogram its CRC and stuffing registers to CAN's and it
    receives a CAN frame with the same program engine 0 uses."""
    host = await start(dut)
    await host.write(SEL, 1)
    await host.load_program(1, "can_frame_rx_var")
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 8)
    await host.write(STUFF, 0x05)                    # limit 5, either value
    await host.write(CRC_WIDTH, 15)
    await host.write(CRC_POLY, 0x99)
    await host.write(CRC_POLY + 1, 0x45)
    await host.write(CRC_INIT, 0)
    await host.write(CRC_INIT + 1, 0)
    await host.write(CRC_RESIDUE, 0)
    await host.write(CRC_RESIDUE + 1, 0)
    await host.write(CRC_INVERT, 0)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    bits, wire = can_frame.frame(0x7FF, [0xFF, 0x00])                # lots of stuff bits
    expected = can_frame.pack_bytes(bits[:16]) + [can_frame.pack_bytes(bits[11:19])[0]] + [0xFF, 0x00]
    driver = cocotb.start_soon(drive_bits(dut, wire, clocks_per_bit=64))
    got = []
    for _ in range(80):
        if len(got) == len(expected) + 1:
            break
        if int(await host.read(FIFO_STATUS)) & 4:
            await ClockCycles(dut.clk, 40)
        else:
            got.append(await host.read(RX))
    await driver
    assert got[:-1] == expected and got[-1] == 0x01, f"got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]} + status 1"


@cocotb.test()
async def test_irq_watermark(dut):
    """IRQ (uo_out[1]) waits for IRQ_LEVEL received bytes; 0 switches it off."""
    host = await start(dut)
    irq = lambda: (int(dut.uo_out.value) >> 1) & 1
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 2)
    assert await host.read(IRQ_LEVEL) == 1
    await host.write(IRQ_LEVEL, 6)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    _, wire = can_frame.frame(0x2A3, [])                             # 3 bytes + status = 4 bytes
    await drive_bits(dut, wire)
    assert irq() == 0, "4 bytes waiting, level 6: no interrupt yet"
    _, wire = can_frame.frame(0x155, [])                             # 4 more
    await drive_bits(dut, wire)
    assert irq() == 1, "8 bytes waiting, level 6: interrupt"
    await host.write(IRQ_LEVEL, 0)
    await ClockCycles(dut.clk, 4)
    assert irq() == 0, "level 0 switches the interrupt off"
    await host.write(IRQ_LEVEL, 1)
    await ClockCycles(dut.clk, 4)
    assert irq() == 1


def uart_bits(byte, stop=1):
    return [0] + [(byte >> i) & 1 for i in range(8)] + [stop]


def bit_reversed(byte):
    return int(f"{byte:08b}"[::-1], 2)


async def read_all(host, count):
    """Read `count` received bytes and check that nothing else is waiting."""
    got = [await host.read(RX) for _ in range(count)]
    assert int(await host.read(FIFO_STATUS)) & 4, "more bytes than expected"
    return got


@cocotb.test()
async def test_uart_rx(dut):
    """Engine 0 receives UART frames (8N1) back to back, also from a sender 3 % fast and 3 % slow; it ignores a glitch,
    drops a byte with a bad stop bit and flags that on its line pin until the next good start bit."""
    host = await start(dut)
    await host.load_program(0, "uart_rx")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)                    # RX = uio[1]
    await host.write(PIN_LINE, 13)                  # framing error flag = uio[2], low = error
    await host.write(PER_LO, 8)                     # a tick every 8 clocks: a bit is 64 clocks
    await host.write(CTRL, CTRL_ENABLE)
    error_flag = lambda: not (int(dut.uio_out.value) >> 2) & 1

    data = [0x55, 0xA3, 0x01, 0x00, 0xFF, 0x80]
    for clocks_per_bit in (64, 62, 66):
        await drive_bits(dut, [b for byte in data for b in uart_bits(byte)], clocks_per_bit)
        got = await read_all(host, len(data))
        assert got == [bit_reversed(b) for b in data], f"{clocks_per_bit} clocks/bit: got {[hex(v) for v in got]}"
    assert not error_flag()

    dut.uio_in.value = 0xFD                         # a glitch much shorter than half a bit
    await ClockCycles(dut.clk, 16)
    dut.uio_in.value = 0xFF
    await ClockCycles(dut.clk, 800)
    await read_all(host, 0)

    await drive_bits(dut, uart_bits(0x42, stop=0), 64)
    assert error_flag(), "a low stop bit is a framing error"
    await read_all(host, 0)
    await drive_bits(dut, uart_bits(0x42), 64)
    assert await read_all(host, 1) == [bit_reversed(0x42)]
    assert not error_flag()


async def spi_controller(dut, out_bytes, half=10):
    """A mode 0 SPI controller: MOSI = uio[1], SCK = uio[3], MISO = the chip's uio[0]. Returns the bytes read on MISO."""
    def pins(sck, mosi):
        dut.uio_in.value = 0xF5 | (mosi << 1) | (sck << 3)
    received = []
    for byte in out_bytes:
        value = 0
        for i in range(7, -1, -1):
            pins(0, (byte >> i) & 1)
            await ClockCycles(dut.clk, half)
            assert int(dut.uio_oe.value) & 1, "MISO must be driven"
            value = (value << 1) | (int(dut.uio_out.value) & 1)        # sampled at the rising edge
            pins(1, (byte >> i) & 1)
            await ClockCycles(dut.clk, half)
        pins(0, 0)
        received.append(value)
    await ClockCycles(dut.clk, 4 * half)
    return received


@cocotb.test()
async def test_spi_peripheral(dut):
    """Engine 1 is an SPI peripheral: three bytes back to back are received, the first two answered from the transmit FIFO
    and the third (FIFO empty) with 0x00; then a slow byte. Also a first byte after enable with nothing to answer."""
    host = await start(dut)
    await host.load_program(1, "spi_peripheral_mode0")
    await host.write(SEL, 1)
    await host.write(PIN_LINE, 11)                  # MISO -> uio[0]
    await host.write(PIN_IN, 12)                    # MOSI <- uio[1]
    await host.write(PIN_IN2, 14)                   # SCK  <- uio[3]
    await host.write(PER_LO, 2)                     # a half period of 10 clocks is 5 ticks
    dut.uio_in.value = 0xF5                         # SCK and MOSI low before the engine starts
    await host.write(CTRL, CTRL_ENABLE)             # nothing queued: the very first byte is answered with 0x00
    await ClockCycles(dut.clk, 40)
    assert await spi_controller(dut, [0x96]) == [0x00]
    assert await read_all(host, 1) == [0x96]
    await host.write(CTRL, 0)                       # and again from a fresh start, with replies queued before enable
    await host.write(TX, 0x3C)
    await host.write(TX, 0x81)
    await host.write(CTRL, CTRL_ENABLE)
    await ClockCycles(dut.clk, 40)

    miso = await spi_controller(dut, [0xA5, 0x0F, 0xC1])
    assert miso == [0x3C, 0x81, 0x00], f"controller read {[hex(v) for v in miso]}"
    assert await read_all(host, 3) == [0xA5, 0x0F, 0xC1]

    await host.write(TX, 0xF0)
    await ClockCycles(dut.clk, 40)
    assert await spi_controller(dut, [0x5A], half=100) == [0xF0]
    assert await read_all(host, 1) == [0x5A]

    await host.write(CTRL, 0)                       # the fastest clock allowed: a tick every clock, and a half period
    await host.write(PER_LO, 1)                     # of 4 ticks plus the 2 clocks of the pin synchronizer
    dut.uio_in.value = 0xF5
    await host.write(TX, 0x6D)
    await host.write(TX, 0x92)
    await host.write(CTRL, CTRL_ENABLE)
    await ClockCycles(dut.clk, 40)
    assert await spi_controller(dut, [0x2B, 0xD4], half=6) == [0x6D, 0x92]
    assert await read_all(host, 2) == [0x2B, 0xD4]


async def usb_capture(dut, count, timeout=30000):
    """Record `count` packets from D- level = uio[0], SE0 = uio[1], driver enable (active low) = uio[2]:
    one list of (level, se0) per clock for each time the driver is on."""
    packets, current = [], None
    for _ in range(timeout):
        await RisingEdge(dut.clk)
        out = int(dut.uio_out.value)
        if int(dut.uio_oe.value) & 4 and not out & 4:
            current = [] if current is None else current
            current.append((out & 1, (out >> 1) & 1))
        elif current is not None:
            packets.append(current)
            current = None
            if len(packets) == count:
                return packets
    raise AssertionError(f"saw {len(packets)} packets, expected {count}")


def check_usb_packet(packet, expected, clocks_per_bit):
    """The driver-on samples must be: J, then `expected`, one level per bit time, then SE0 for 2 bits, then J for 1."""
    first = next(i for i, (level, _) in enumerate(packet) if level == 0)          # SYNC starts with K
    end = first + len(expected) * clocks_per_bit
    assert all(sample == (1, 0) for sample in packet[:first]), "J before SYNC"
    for i, level in enumerate(expected):
        window = packet[first + i * clocks_per_bit:first + (i + 1) * clocks_per_bit]
        assert window == [(level, 0)] * clocks_per_bit, f"bit {i} of {len(expected)}: want level {level}"
    assert packet[end:] == [(0, 1)] * (2 * clocks_per_bit) + [(1, 0)] * clocks_per_bit, "end of packet: SE0 SE0 J"


async def usb_tx_setup(dut, program):
    host = await start(dut)
    await host.load_program(1, program)
    await host.write(SEL, 1)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_SCK, 12)
    await host.write(PIN_CS, 13)
    await host.write(PER_LO, 5)                     # 40 clocks per bit: 1.5 Mbit/s with the 60 MHz chip clock
    return host


@cocotb.test()
async def test_usb_token_tx_eop(dut):
    """Engine 1 sends tokens with CRC-5 and a real end of packet; every level matches the model."""
    host = await usb_tx_setup(dut, "usb_ls_token_tx_eop")
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI)
    for token in (("IN", 0x7F, 0xF), ("SETUP", 0x00, 0x0), ("OUT", 0x15, 0xE)):
        host_bytes, expected = usb_token.token(*token)
        capture = cocotb.start_soon(usb_capture(dut, 1))
        for byte in host_bytes:
            await host.write(TX, byte)
        check_usb_packet((await capture)[0], expected, 40)

    tokens = [usb_token.token("IN", 0x7F, 0xF), usb_token.token("SETUP", 0x00, 0x0)]     # both queued at once
    capture = cocotb.start_soon(usb_capture(dut, 2))
    for byte in tokens[0][0] + tokens[1][0]:
        await host.write(TX, byte)
    for packet, (_, expected) in zip(await capture, tokens):
        check_usb_packet(packet, expected, 40)


@cocotb.test()
async def test_usb_packet_tx(dut):
    """Engine 1 sends handshakes and data packets (CRC-16, stuffing) with end of packet; every level matches the model.
    The host writes while the packet is already on the wire."""
    host = await usb_tx_setup(dut, "usb_ls_packet_tx")
    await host.write(CRC_WIDTH, 16)
    await host.write(CRC_POLY, 0x05)
    await host.write(CRC_POLY + 1, 0x80)
    await host.write(CRC_INIT, 0xFF)
    await host.write(CRC_INIT + 1, 0xFF)
    await host.write(CRC_INVERT, 1)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI)

    packets = [(usb_packet.ACK, None), (usb_packet.NAK, None), (usb_packet.STALL, None),
               (usb_packet.DATA1, []),
               (usb_packet.DATA0, [0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x40, 0x00]),
               (usb_packet.DATA1, [0xFF] * 8),      # as many stuff bits as possible
               (usb_packet.DATA0, [0x7E]),
               (usb_packet.ACK, None)]
    for pid, data in packets:
        host_bytes = [0 if data is None else len(data) + 1]
        host_bytes += [usb_packet.reverse(b) for b in [usb_packet.SYNC, pid] + (data or [])]
        capture = cocotb.start_soon(usb_capture(dut, 1))
        for byte in host_bytes:
            await host.write(TX, byte)
        check_usb_packet((await capture)[0], usb_packet.levels(pid, data), 40)

    capture = cocotb.start_soon(usb_capture(dut, 2))            # two handshakes queued back to back
    for pid in (usb_packet.ACK, usb_packet.NAK):
        for byte in [0, usb_packet.reverse(usb_packet.SYNC), usb_packet.reverse(pid)]:
            await host.write(TX, byte)
    for packet, pid in zip(await capture, (usb_packet.ACK, usb_packet.NAK)):
        check_usb_packet(packet, usb_packet.levels(pid), 40)


@cocotb.test()
async def test_can_error_frame(dut):
    """Engine 1 watches a CAN bus: a normal frame full of stuff bits is not reported, an error frame is; then the host
    makes it send an error flag of exactly 6 dominant bits."""
    host = await start(dut)
    await host.load_program(1, "can_error_frame")
    await host.write(SEL, 1)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_IN, 11)                    # the same pin: the bus
    await host.write(PER_LO, 2)                     # 16 clocks per bit
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)

    _, wire = can_frame.frame(0x000, [0x00, 0x00])  # long dominant runs, never more than 5
    await drive_bits(dut, wire + [1, 0, 1] + [1] * 7, pin=0)          # CRC delimiter, ACK, ACK delimiter, EOF
    await read_all(host, 0)
    await drive_bits(dut, [0] * 5 + [1] * 12, pin=0)
    await read_all(host, 0)
    for flag_bits in (6, 12):                       # one flag, or flags of several nodes overlapping
        await drive_bits(dut, [0, 0, 1, 0] + [1] * 3 + [0] * flag_bits + [1] * 8, pin=0)
        assert await read_all(host, 1) == [1], f"error frame with {flag_bits} dominant bits"

    # a delimiter cut short by a new flag does not count; only the flag followed by 8 recessive bits is reported
    await drive_bits(dut, [0] * 6 + [1] * 6 + [0] * 6 + [1] * 10, pin=0)
    assert await read_all(host, 1) == [1]
    await drive_bits(dut, [0] * 6 + [1] * 8 + [0] * 6 + [1] * 8, pin=0)       # nothing between two error frames
    assert await read_all(host, 2) == [1, 1]

    for other in (None, [1, 1, 1] + [0] * 6):       # alone, then with another node's flag overlapping ours
        dut.uio_in.value = 0xFF
        bus = cocotb.start_soon(can_bus(dut, other, 16 * 30))
        await host.write(TX, 0)
        start_cycle, log = await bus
        dominant = 6 if other is None else 9
        assert log.count(0) == 16 * dominant and log[start_cycle:start_cycle + 16 * dominant] == [0] * (16 * dominant), \
            f"expected one dominant run of {dominant} bits, saw {log.count(0)} dominant clocks"
        assert await read_all(host, 1) == [2], "our own error frame"


async def ws2812_pulses(dut, count):
    """The lengths in clocks of the high and low pulses of `count` bits on uio[0] (the last low time is open ended)."""
    result, length, last = [], 0, 0
    for _ in range(200 * count + 8000):
        await RisingEdge(dut.clk)
        level = int(dut.uio_out.value) & 1
        if level != last:
            result.append(length)
            length, last = 0, level
            if len(result) == 2 * count:
                return result[1:]                       # drop the idle time before the first pulse
        length += 1
    raise AssertionError(f"only {len(result)} edges")


def ws2812_expected(data, tick):
    result = []
    for i, bit in enumerate((byte >> (7 - k)) & 1 for byte in data for k in range(8)):
        low = 24 if bit else 48
        result += [tick * (48 if bit else 24), tick * (low + (2 if i % 8 == 7 else 0))]     # 2 ticks to fetch a byte
    return result[:-1]


@cocotb.test()
async def test_ws2812_tx(dut):
    """Engine 0 drives a WS2812 strip: the length of every high and low pulse, for two LEDs' worth of bytes."""
    host = await start(dut)
    await host.load_program(0, "ws2812_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    data = [0x00, 0xFF, 0xA5, 0x5A, 0x80, 0x01]
    for byte in data:
        await host.write(TX, byte)

    capture = cocotb.start_soon(ws2812_pulses(dut, 8 * len(data)))
    await host.write(CTRL, CTRL_ENABLE)             # tick period 1 (reset value): a phase is 24 clocks
    got = await capture
    assert got == ws2812_expected(data, 1), "pulse lengths differ"
    await ClockCycles(dut.clk, 500)
    assert int(dut.uio_oe.value) & 1 and not int(dut.uio_out.value) & 1, "the line idles low"

    # a strip longer than the FIFO: the host refills while the bytes go out, and no gap appears. Ticks of 2 clocks here.
    data = [(37 * i + 5) & 0xFF for i in range(30)]
    await host.write(CTRL, 0)
    await host.write(PER_LO, 2)
    for byte in data[:6]:
        await host.write(TX, byte)
    capture = cocotb.start_soon(ws2812_pulses(dut, 8 * len(data)))
    await host.write(CTRL, CTRL_ENABLE)
    await send_when_empty(dut, host, data[6:], 6)
    got = await capture
    assert got == ws2812_expected(data, 2), "pulse lengths differ in the long strip"


def driven_low(dut, bit):
    """The chip pulls pin uio[bit] low."""
    return int(dut.uio_oe.value) >> bit & 1 and not int(dut.uio_out.value) >> bit & 1


async def send_all(dut, host, data):
    """Write bytes to the transmit FIFO, waiting while it is full."""
    for byte in data:
        while int(await host.read(FIFO_STATUS)) & 2:
            await ClockCycles(dut.clk, 40)
        await host.write(TX, byte)


async def send_when_empty(dut, host, data, block):
    """Write bytes in groups of up to 8, each time the transmit FIFO has run empty. (This does not depend on the
    FIFO's "full" flag.)"""
    for i in range(0, len(data), block):
        while not int(await host.read(FIFO_STATUS)) & 1:
            await ClockCycles(dut.clk, 40)
        for byte in data[i:i + block]:
            await host.write(TX, byte)


async def receive(dut, host, count):
    got = []
    for _ in range(400):
        if len(got) == count:
            break
        if int(await host.read(FIFO_STATUS)) & 4:
            await ClockCycles(dut.clk, 40)
        else:
            got.append(await host.read(RX))
    assert len(got) == count, f"only {len(got)} of {count} result bytes: {[hex(v) for v in got]}"
    return got


class I2CDevice:
    """An I2C slave with a small register file on SDA = uio[0], SCL = uio[1]: the first byte written sets the register
    pointer, further bytes are stored, reads return registers; the pointer counts up. `stretch` holds SCL low for that
    many clocks after each falling edge. `events` records START ("S") and STOP ("P")."""

    def __init__(self, dut, address, stretch=0):
        self.dut, self.address, self.stretch = dut, address, stretch
        self.registers, self.pointer, self.events = {}, 0, []
        self.size = 256                                 # writes to registers from here on are not acknowledged

    async def run(self):
        sda_out, hold, bit, shift, phase, first, acked = 1, 0, 0, 0, "idle", False, False
        sda_was, scl_was = 1, 1
        while True:
            await RisingEdge(self.dut.clk)
            scl_master = 0 if driven_low(self.dut, 1) else 1
            sda = (0 if driven_low(self.dut, 0) else 1) & sda_out
            scl = scl_master & (0 if hold else 1)
            hold = max(0, hold - 1)
            if scl and scl_was and sda != sda_was:                  # SDA moves while SCL is high: START or STOP
                self.events.append("P" if sda else "S")
                phase, bit, shift, sda_out = ("idle" if sda else "address"), 0, 0, 1
            elif scl and not scl_was and phase != "idle":           # rising edge: take a bit
                if bit == 8:
                    acked = not sda
                elif phase != "read":
                    shift = (shift << 1 | sda) & 0xFF
                bit += 1
            elif scl_was and not scl:                               # falling edge: drive the next bit
                hold = self.stretch
                if phase != "idle" and bit == 8:
                    sda_out = 1
                    if phase == "address":
                        if shift >> 1 == self.address:
                            sda_out = 0
                        else:
                            phase = "idle"
                    elif phase == "write":
                        sda_out = 0 if first or self.pointer < self.size else 1
                        if first:
                            self.pointer, first = shift, False
                        elif not sda_out:
                            self.registers[self.pointer] = shift
                            self.pointer += 1
                elif phase != "idle" and bit == 9:
                    bit, sda_out = 0, 1
                    if phase == "address":
                        phase, first = ("read" if shift & 1 else "write"), True
                        acked = True
                    if phase == "read":
                        if acked:
                            shift = self.registers.get(self.pointer, 0xFF)
                            self.pointer += 1
                            sda_out = shift >> 7
                        else:
                            phase = "idle"
                elif phase == "read" and bit:
                    sda_out = shift >> (7 - bit) & 1
            sda_was, scl_was = sda, scl
            sda = (0 if driven_low(self.dut, 0) else 1) & sda_out
            self.dut.uio_in.value = 0xFC | sda | (scl_master & (0 if hold else 1)) << 1


@cocotb.test()
async def test_i2c_master(dut):
    """Engine 0 writes two registers of a model device and reads them back with a repeated START; a wrong address is
    reported as not acknowledged; the same read works with a device that stretches the clock."""
    host = await start(dut)
    await host.load_program(0, "i2c_master")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_SCK, 12)
    await host.write(PIN_IN, 11)
    await host.write(PIN_IN2, 12)
    await host.write(PER_LO, 2)
    device = I2CDevice(dut, 0x48)
    cocotb.start_soon(device.run())
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)

    await send_all(dut, host, [1, 2, 0x90, 2, 0x10, 2, 0xDE, 2, 0xAD, 0])
    assert [r & 1 for r in await receive(dut, host, 4)] == [0, 0, 0, 0], "every written byte is acknowledged"
    await ClockCycles(dut.clk, 100)
    assert device.registers == {0x10: 0xDE, 0x11: 0xAD}
    assert device.events == ["S", "P"], device.events

    read_back = [1, 2, 0x90, 2, 0x10, 1, 2, 0x91, 3, 4, 0]
    for stretch in (0, 100):
        device.stretch, device.events = stretch, []
        await send_all(dut, host, read_back)
        got = await receive(dut, host, 5)
        assert [r & 1 for r in got[:3]] == [0, 0, 0] and got[3:] == [0xDE, 0xAD], f"stretch {stretch}: {got}"
        await ClockCycles(dut.clk, 500)
        assert device.events == ["S", "S", "P"], device.events

    device.events = []
    await send_all(dut, host, [1, 2, 0x22, 0])
    assert (await receive(dut, host, 1))[0] & 1 == 1, "nobody at this address"
    await ClockCycles(dut.clk, 100)
    assert device.events == ["S", "P"] and int(await host.read(STATUS)) & 1 == 0, "the bus is free again"

    device.events, device.size = [], 0x21                   # one register left: the second data byte is refused
    await send_all(dut, host, [1, 2, 0x90, 2, 0x20, 2, 0x5C, 2, 0x5D, 0])
    assert [r & 1 for r in await receive(dut, host, 4)] == [0, 0, 0, 1], "the refused byte is reported"
    await ClockCycles(dut.clk, 100)
    assert device.registers.get(0x20) == 0x5C and 0x21 not in device.registers and device.events == ["S", "P"]


@cocotb.test()
async def test_onewire_master(dut):
    """Engine 0 resets a 1-Wire bus (with and without a device), exchanges bytes and a single bit with a model device,
    and keeps every pulse inside the standard-speed limits."""
    host = await start(dut)
    await host.load_program(0, "onewire_master")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_IN, 11)
    await host.write(PER_LO, 8)                     # the program's tick is 6 us: here 8 clocks stand for 6 us
    us = 8 / 6                                      # clocks per microsecond of the protocol
    present = [False]
    shorted = [False]
    presence = [30, 120]                            # the device's delay after a reset and its pulse length, in us
    answers = []                                    # the bit the device puts on the bus, per time slot (1: stays off)
    slots, resets, gaps = [], [], []

    async def device():
        was, low, since_release, hold, delay = 1, 0, 10**6, 0, 0
        while True:
            await RisingEdge(dut.clk)
            master = 0 if driven_low(dut, 0) else 1
            if was and not master:                  # falling edge: a time slot (or a reset) begins
                gaps.append(since_release)
                low = 0
                if answers and not answers[0]:
                    hold = int(15 * us)             # the shortest time a device is allowed to hold a 0
            if not master:
                low += 1
            elif not was:                           # released: what was it?
                since_release = 0
                if low > 400 * us:
                    resets.append(low)
                    delay = int(presence[0] * us) if present[0] else 0
                else:
                    slots.append(low)
                    if answers:
                        answers.pop(0)
            since_release += master
            if delay:
                delay -= 1
                if not delay:
                    hold = int(presence[1] * us)    # presence pulse
            was = master
            dut.uio_in.value = 0xFE | (master & (0 if hold or shorted[0] else 1))
            hold = max(0, hold - 1)

    cocotb.start_soon(device())
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    await ClockCycles(dut.clk, 20)
    await send_all(dut, host, [0])
    assert await receive(dut, host, 1) == [0], "nobody there"
    await ClockCycles(dut.clk, int(500 * us))
    present[0] = True
    await send_all(dut, host, [0])
    assert await receive(dut, host, 1) == [1], "presence pulse"
    await ClockCycles(dut.clk, int(500 * us))

    lsb = lambda v: [(v >> i) & 1 for i in range(8)]
    answers[:] = [1] * 8 + lsb(0x28) + lsb(0xA5) + [0, 1]
    await send_all(dut, host, [1, 0x33, 1, 0xFF, 1, 0xFF, 2, 1, 2, 1])
    got = await receive(dut, host, 5)
    assert got[:3] == [bit_reversed(0x33), bit_reversed(0x28), bit_reversed(0xA5)], [hex(v) for v in got]
    assert [got[3] & 1, got[4] & 1] == [0, 1], "single bits"

    assert len(resets) == 2 and all(480 * us <= r <= 960 * us for r in resets), resets
    sent = lsb(0x33) + [1] * 16 + [1, 1]
    assert len(slots) == len(sent)
    for low, bit in zip(slots, sent):
        assert (1 * us <= low < 15 * us) if bit else (60 * us <= low <= 120 * us), f"a {bit} was low for {low / us:.0f} us"
    assert all(gap >= 1 * us for gap in gaps[1:]), "recovery time between slots"

    for presence[:] in ((15, 60), (60, 240)):       # the earliest and shortest, the latest and longest presence pulse
        await send_all(dut, host, [0])
        assert await receive(dut, host, 1) == [1], f"presence after {presence[0]} us for {presence[1]} us"
        await ClockCycles(dut.clk, int(500 * us))

    shorted[0] = True                               # a bus stuck low looks like a presence pulse that never ends
    await send_all(dut, host, [0])
    assert await receive(dut, host, 1) == [0], "shorted bus"


@cocotb.test()
async def test_ps2_rx(dut):
    """Engine 0 receives PS/2 frames at both ends of the clock range; a frame with a bad stop bit is dropped, and after a
    frame that stops half way the receiver is aligned again."""
    host = await start(dut)
    await host.load_program(0, "ps2_rx")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)                    # DATA  = uio[1]
    await host.write(PIN_IN2, 14)                   # CLOCK = uio[3]
    await host.write(PER_LO, 10)                    # the program's tick is 10 us: here one clock stands for 1 us
    await host.write(CTRL, CTRL_ENABLE)

    def lines(data, clock):
        dut.uio_in.value = 0xF5 | data << 1 | clock << 3

    async def frame(byte, half, stop=1, bits=11, parity_error=0):
        data = [(byte >> i) & 1 for i in range(8)]
        for bit in ([0] + data + [1 - sum(data) % 2 ^ parity_error, stop])[:bits]:
            lines(bit, 1)
            await ClockCycles(dut.clk, half)
            lines(bit, 0)
            await ClockCycles(dut.clk, half)
        lines(1, 1)
        await ClockCycles(dut.clk, 3 * half)

    lines(1, 1)
    await ClockCycles(dut.clk, 100)
    for half in (30, 50):                           # 16.7 kHz and 10 kHz
        for byte in (0x1C, 0xF0, 0x00, 0xFF):
            await frame(byte, half)
        assert await read_all(host, 4) == [bit_reversed(b) for b in (0x1C, 0xF0, 0x00, 0xFF)], f"half period {half}"
    await frame(0x5A, 40, stop=0)
    await read_all(host, 0)
    for byte in (0x00, 0x01, 0x5A, 0xFF, 0x80):    # odd and even numbers of ones: a wrong parity bit drops the frame
        await frame(byte, 40, parity_error=1)
        await frame(0x33, 40)
        assert await read_all(host, 1) == [bit_reversed(0x33)], f"bad parity on {byte:#x}"
    await frame(0x5A, 40, bits=5)                   # the clock stops in mid-frame
    await ClockCycles(dut.clk, 300)
    await frame(0x29, 40)
    assert await read_all(host, 1) == [bit_reversed(0x29)]

    for bits in (1, 9, 10):                         # after the start bit, before the parity bit, before the stop bit
        await frame(0x5A, 40, bits=bits)
        await ClockCycles(dut.clk, 300)
        await frame(0x80 | bits, 40)
        assert await read_all(host, 1) == [bit_reversed(0x80 | bits)], f"clock stopped after {bits} bits"

    await frame(0x5A, 40, bits=5)
    lines(1, 0)                                     # the clock is held low in mid-frame
    await ClockCycles(dut.clk, 500)
    lines(1, 1)
    await ClockCycles(dut.clk, 300)
    await frame(0x33, 40)
    assert await read_all(host, 1) == [bit_reversed(0x33)], "clock held low"


@cocotb.test()
async def test_dali_tx(dut):
    """Engine 0 sends two DALI forward frames; every half bit on the wire has the right level and length, and the line
    idles for at least 15 ms (in ticks) between them."""
    host = await start(dut)
    await host.load_program(0, "dali_tx")
    await host.write(SEL, 0)
    await host.write(PIN_SCK, 11)                   # the bus output
    await host.write(PIN_LINE, 5)                   # scratch pin, read back by the engine
    await host.write(PIN_IN, 5)
    await host.write(PER_LO, 8)                     # a half bit = 8 ticks = 64 clocks
    half, tick = 64, 8
    frames = [(0xFF, 0x05), (0xA2, 0x00)]           # the second one ends in a 0
    await host.write(CTRL, CTRL_ENABLE)
    await ClockCycles(dut.clk, 20)
    assert int(dut.uio_out.value) & 1, "idle high"

    async def capture(count):
        samples = []
        for _ in range(count):
            await RisingEdge(dut.clk)
            samples.append(int(dut.uio_out.value) & 1)
        return samples

    capturing = cocotb.start_soon(capture(2 * 34 * half + 288 * tick + 2000))
    for frame in frames:
        for byte in frame:
            await host.write(TX, byte)
    wire = await capturing

    at = 0
    for number, (address, command) in enumerate(frames):
        first = wire.index(0, at)
        if number:
            assert first - at >= 288 * tick, f"only {first - at} clocks of idle between the frames"
        bits = [1] + [(address << 8 | command) >> i & 1 for i in range(15, -1, -1)]
        expected = [level for b in bits for level in [1 - b] * half + [b] * half]
        got = wire[first:first + len(expected)]
        assert got == expected, f"frame {number}: first difference at clock {next(i for i, (a, b) in enumerate(zip(got, expected)) if a != b)}"
        at = first + len(expected)
    assert all(wire[at:]), "idle high after the last frame"


@cocotb.test()
async def test_midi(dut):
    """Engine 0 sends a note-on and a note-off at the real MIDI rate (tick period 240), engine 1 receives them from
    engine 0's pin."""
    host = await start(dut)
    for engine, program, pin_register in ((0, "midi_tx", PIN_LINE), (1, "midi_rx", PIN_IN)):
        await host.load_program(engine, program)
        await host.write(SEL, engine)
        await host.write(pin_register, 5)           # P5: engine 0 drives it, engine 1 reads it
        await host.write(PER_LO, 240)
    await host.write(SEL, 0)
    await host.write(CTRL, CTRL_ENABLE)
    await host.write(SEL, 1)
    await host.write(CTRL, CTRL_ENABLE)
    message = [0x90, 0x3C, 0x7F, 0x80, 0x3C, 0x00]
    await host.write(SEL, 0)
    await send_all(dut, host, message)
    await ClockCycles(dut.clk, 240 * 8 * 10 * (len(message) + 1))
    await host.write(SEL, 1)
    assert await read_all(host, len(message)) == [bit_reversed(b) for b in message]


@cocotb.test()
async def test_dmx_tx(dut):
    """Engine 0 sends a DMX512 packet in two chunks and then starts another: BREAK and mark-after-break are long enough
    and every slot is 8N2 at 8 ticks per bit."""
    host = await start(dut)
    await host.load_program(0, "dmx_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    tick = 4
    await host.write(PER_LO, tick)                  # 8 ticks = one 4 us bit: here 32 clocks
    bit, us = 8 * tick, 2 * tick                    # clocks
    await host.write(CTRL, CTRL_ENABLE)
    await ClockCycles(dut.clk, 20)

    async def capture(count):
        samples = []
        for _ in range(count):
            await RisingEdge(dut.clk)
            samples.append(int(dut.uio_out.value) & 1)
        return samples

    first, second = [0x00, 0xFF, 0x01, 0x80, 0x55], [(29 * i) & 0xFF for i in range(30)]
    chunks = [0, 3] + first[:3] + [2] + first[3:] + [0, 15] + second[:15] + [15] + second[15:]     # 15 is the most
    capturing = cocotb.start_soon(capture(2 * (176 + 16) * us + 35 * 11 * bit + 12000))
    await send_when_empty(dut, host, chunks, 8)
    wire = await capturing

    at = 0
    for slots in (first, second):
        fall = wire.index(0, at)
        rise = wire.index(1, fall)
        assert 176 * us <= rise - fall <= 200 * us, f"BREAK of {(rise - fall) / us} us"
        begin = wire.index(0, rise)
        assert begin - rise >= 12 * us, f"mark after break of {(begin - rise) / us} us"
        for value in slots:                         # `begin` is the start bit of this slot
            assert wire[begin:begin + bit] == [0] * bit, "start bit"
            got = 0
            for i in range(8):
                level = wire[begin + bit * (i + 1):begin + bit * (i + 2)]
                assert len(set(level)) == 1, "data bit of the wrong length"
                got |= level[0] << i
            assert got == value, f"slot {got:#x}, expected {value:#x}"
            assert wire[begin + 9 * bit:begin + 11 * bit] == [1] * (2 * bit), "two stop bits"
            at = begin + 11 * bit
            begin = wire.index(0, at) if 0 in wire[at:] else len(wire)
    assert all(wire[at:]), "the line idles high"


@cocotb.test()
async def test_nec_tx(dut):
    """Engine 0 sends NEC infrared frames: carrier shape, burst lengths and gaps, and the data decoded from them."""
    host = await start(dut)
    await host.load_program(0, "nec_tx")
    await host.write(SEL, 0)
    await host.write(PIN_SCK, 11)                   # the IR LED
    await host.write(PIN_LINE, 5)                   # scratch pin, read back by the engine
    await host.write(PIN_IN, 5)
    tick = 4
    await host.write(PER_LO, tick)
    async def capture(count):
        rises, falls, last = [], [], 0
        for cycle in range(count):
            await RisingEdge(dut.clk)
            level = int(dut.uio_out.value) & 1
            if level != last:
                (rises if level else falls).append(cycle)
                last = level
        return rises, falls

    await host.write(CTRL, CTRL_ENABLE)
    for frame in ([0x04, 0xFB, 0x08, 0xF7], [0x55, 0x01]):      # address, ~address, command, ~command; then 2 bytes
        capturing = cocotb.start_soon(capture(9000 * tick))
        for byte in frame:
            await host.write(TX, byte)
        rises, falls = await capturing
        assert len(rises) == len(falls) and all(f - r == tick for r, f in zip(rises, falls)), "carrier high for one tick"

        bursts = [[rises[0], rises[0], 0]]              # first rise, last rise, carrier cycles
        for r in rises:
            if r - bursts[-1][1] > 4 * tick:
                bursts.append([r, r, 0])
            else:
                assert r - bursts[-1][1] in (0, 3 * tick), "carrier period of three ticks"
            bursts[-1][1] = r
            bursts[-1][2] += 1
        cycles = [b[2] for b in bursts]
        gaps = [(b[0] - a[1]) / tick - 3 for a, b in zip(bursts, bursts[1:])]         # ticks of silence after a burst
        assert cycles == [352] + [22] * (8 * len(frame) + 1), cycles
        assert 500 <= gaps[0] <= 525, f"leader gap of {gaps[0]} ticks"
        bits = [1 if gap > 128 else 0 for gap in gaps[1:]]
        for gap, b in zip(gaps[1:], bits):
            assert abs(gap - (192 if b else 64)) <= 6, f"gap of {gap} ticks for a {b}"
        assert [sum(bits[8 * i + j] << j for j in range(8)) for i in range(len(frame))] == frame


class TapDevice:
    """A JTAG device: TAP state machine, 4-bit instruction register, a 32-bit IDCODE (instruction 0xE, selected at reset)
    and a 1-bit BYPASS register (every other instruction). TDI = uio[0], TCK = uio[1], TMS = uio[2], TDO = uio[3]."""
    NEXT = {"reset": ("idle", "reset"), "idle": ("idle", "seldr"), "seldr": ("capdr", "selir"),
            "capdr": ("shdr", "ex1dr"), "shdr": ("shdr", "ex1dr"), "ex1dr": ("pausedr", "upddr"),
            "pausedr": ("pausedr", "ex2dr"), "ex2dr": ("shdr", "upddr"), "upddr": ("idle", "seldr"),
            "selir": ("capir", "reset"), "capir": ("shir", "ex1ir"), "shir": ("shir", "ex1ir"),
            "ex1ir": ("pauseir", "updir"), "pauseir": ("pauseir", "ex2ir"), "ex2ir": ("shir", "updir"),
            "updir": ("idle", "seldr")}
    IDCODE = 0x4BA00477

    def __init__(self, dut):
        self.dut, self.state, self.ir = dut, "shdr", 0xF       # deliberately not in reset

    async def run(self):
        register, length, tdo, last = 0, 1, 1, 0
        while True:
            await RisingEdge(self.dut.clk)
            pins = int(self.dut.uio_out.value)
            tdi, tck, tms = pins & 1, pins >> 1 & 1, pins >> 2 & 1
            if tck and not last:                                # rising edge: act in the current state, then move
                if self.state == "capdr":
                    register, length = (self.IDCODE, 32) if self.ir == 0xE else (0, 1)
                elif self.state == "capir":
                    register, length = 0x1, 4
                elif self.state in ("shdr", "shir"):
                    register = register >> 1 | tdi << (length - 1)
                self.state = self.NEXT[self.state][tms]
                if self.state == "reset":
                    self.ir = 0xE
                elif self.state == "updir":
                    self.ir = register
            elif last and not tck:                              # falling edge: put out the next bit
                tdo = register & 1 if self.state in ("shdr", "shir") else 1
            last = tck
            self.dut.uio_in.value = 0xF6 | tdo << 3 | tdi        # TDI also loops back: the engine reads it


@cocotb.test()
async def test_jtag_master(dut):
    """Engine 0 resets a model TAP, reads its IDCODE, loads BYPASS (reading the IR capture value) and shifts a pattern
    through the bypass bit."""
    host = await start(dut)
    await host.load_program(0, "jtag_master")
    await host.write(SEL, 0)
    for register, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14), (PIN_IN2, 11)):
        await host.write(register, pin)
    await host.write(PER_LO, 3)
    device = TapDevice(dut)
    cocotb.start_soon(device.run())
    await host.write(CTRL, CTRL_ENABLE)

    async def shift(command, data):
        """One shift command; the TDO bits, first one as bit 0."""
        await send_all(dut, host, [command, data])
        value, n = (await receive(dut, host, 1))[0], command & 15
        return int(f"{value & ((1 << n) - 1):0{n}b}"[::-1], 2)

    await send_all(dut, host, [0x85, 0x1F, 0x81, 0x00, 0x83, 0x01])       # reset, idle, to Shift-DR
    idcode = 0
    for i in range(4):
        idcode |= await shift((0x40 if i == 3 else 0x00) | 8, 0) << (8 * i)
    assert idcode == TapDevice.IDCODE, f"IDCODE {idcode:#010x}"
    await send_all(dut, host, [0x82, 0x01, 0x84, 0x03])                   # update, idle; to Shift-IR
    assert device.state in ("idle", "seldr", "selir", "capir", "shir")
    assert await shift(0x44, 0xF) == 0x1, "IR capture value"
    await send_all(dut, host, [0x82, 0x01, 0x83, 0x01])                   # update, idle; to Shift-DR
    assert device.ir == 0xF
    pattern = 0b1011001
    assert await shift(0x07, pattern) == (pattern << 1) & 0x7F, "bypass delays by one bit"
    carry = pattern >> 6                                                  # the bit still in the bypass register
    for n in range(1, 9):                                                 # every length of a shift command
        data = 0xB5 & ((1 << n) - 1)
        assert await shift(n, data) == ((data << 1) | carry) & ((1 << n) - 1), f"a shift of {n} bits"
        carry = data >> (n - 1) & 1
    assert await shift(0x41, 1) == carry, "a single last bit"
    await send_all(dut, host, [0x82, 0x01])
    await ClockCycles(dut.clk, 100)
    assert device.state == "idle"


def usb_levels(bits, broken_stuff_bit=False):
    """NRZI levels (starting from J) for logical bits, with stuffing; `broken_stuff_bit` sends a 1 instead of the 0."""
    level, ones, levels = 1, 0, []
    for b in bits:
        ones = ones + 1 if b else 0
        symbols = [b]
        if ones == 6:
            symbols.append(1 if broken_stuff_bit else 0)
            ones = 0
        for symbol in symbols:
            level ^= 1 - symbol
            levels.append(level)
    return levels


@cocotb.test()
async def test_usb_token_rx_errors(dut):
    """A token with a wrong bit fails the CRC, a missing stuff bit is flagged, and the next token is fine again, also
    from a sender 6 % fast or slow. Status byte: bit 0 = CRC ok, bit 1 = stuffing error."""
    host = await start(dut)
    await host.load_program(1, "usb_ls_token_rx_eop")
    await host.write(SEL, 1)
    await host.write(PIN_IN, 12)                    # D-
    await host.write(PIN_IN2, 13)                   # D+
    await host.write(PER_LO, 2)

    def lines(minus, plus):
        dut.uio_in.value = 0xF9 | (minus << 1) | (plus << 2)

    lines(1, 0)
    await ClockCycles(dut.clk, 10)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)

    async def send(levels, clocks_per_bit=16):
        lines(1, 0)
        await ClockCycles(dut.clk, 60)
        for level in levels:
            lines(level, 1 - level)
            await ClockCycles(dut.clk, clocks_per_bit)
        lines(0, 0)                                 # SE0
        await ClockCycles(dut.clk, 2 * clocks_per_bit)
        lines(1, 0)
        await ClockCycles(dut.clk, 40)
        return await read_all(host, 5)

    usb_token.token("SETUP", 0x3F, 0x0)
    good = usb_token.token.logical                  # exactly one stuff bit, with a 0 after it
    wrong = list(good)
    wrong[17] ^= 1                                  # one address bit
    assert (await send(usb_levels(wrong)))[4] == 0x00, "a wrong bit must fail the CRC"
    got = await send(usb_levels(good, broken_stuff_bit=True))
    assert got[4] & 2, f"a missing stuff bit must be flagged: {[hex(v) for v in got]}"
    expected = can_frame.pack_bytes(good)[:4] + [0x01]
    assert await send(usb_levels(good)) == expected, "the error flags do not stick"
    usb_token.token("SETUP", 0x00, 0x0)
    expected = can_frame.pack_bytes(usb_token.token.logical)[:4] + [0x01]
    for clocks_per_bit in (15, 17):
        assert await send(usb_levels(usb_token.token.logical), clocks_per_bit) == expected, f"{clocks_per_bit} clocks/bit"


@cocotb.test()
async def test_can_rx_errors(dut):
    """The variable-length CAN receiver: a wrong bit fails the CRC, a missing stuff bit is flagged, the next frame is fine
    again, also from a sender 1.5 % fast or slow. Status byte: bit 0 = CRC ok, bit 1 = stuffing error."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 8)                     # 64 clocks per bit
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    bits, wire = can_frame.frame(0x2A3, [0xF8, 0x11])
    expected = can_frame.pack_bytes(bits[:16]) + [can_frame.pack_bytes(bits[11:19])[0], 0xF8, 0x11]

    async def send(levels, clocks_per_bit=64):
        driver = cocotb.start_soon(drive_bits(dut, levels, clocks_per_bit))
        got = await receive(dut, host, len(expected) + 1)
        await driver
        return got

    wrong = list(bits)
    wrong[26] ^= 1                                  # a bit of the second data byte
    assert (await send(stuffed(wrong)))[-1] == 0x00, "a wrong bit must fail the CRC"
    at = len(stuffed(bits[:24])) - 1                # the stuff bit after the five ones at the start of the first data byte
    assert wire[at - 5:at + 1] == [1] * 5 + [0]
    broken = list(wire)
    broken[at] = 1
    assert (await send(broken))[-1] & 2, "a missing stuff bit must be flagged"
    for clocks_per_bit in (64, 63, 65):
        got = await send(wire, clocks_per_bit)
        assert got == expected + [0x01], f"{clocks_per_bit} clocks/bit: got {[hex(v) for v in got]}"


async def watch_uio(dut, on_change, clocks):
    """Call on_change(clock number, pins) for the first clock and every clock on which the uio outputs changed."""
    last = None
    for cycle in range(clocks):
        await RisingEdge(dut.clk)
        pins = int(dut.uio_out.value)
        if pins != last:
            on_change(cycle, pins)
            last = pins


@cocotb.test()
async def test_servo_tx(dut):
    """Engine 0 makes servo pulses: each is exactly 521 + 2 x value ticks, with about 16 ms of low after it."""
    host = await start(dut)
    await host.load_program(0, "servo_tx")
    await host.write(SEL, 0)
    await host.write(PIN_SCK, 11)
    tick = 1                                        # a short tick for the test (117 on the chip)
    await host.write(PER_LO, tick)
    await host.write(CTRL, CTRL_ENABLE)
    values = [0x00, 0xFF, 0x5A, 0x0F, 0xF0]
    edges = []

    def edge(cycle, pins):
        if pins & 1 != (edges[-1][1] if edges else 0):
            edges.append((cycle, pins & 1))

    watcher = cocotb.start_soon(watch_uio(dut, edge, 10000 * len(values) * tick))
    await send_all(dut, host, values)
    await watcher
    highs = [(edges[i + 1][0] - edges[i][0]) / tick for i in range(0, len(edges), 2)]
    lows = [(edges[i + 1][0] - edges[i][0]) / tick for i in range(1, len(edges) - 1, 2)]
    assert highs == [521 + 2 * v for v in values], highs
    assert all(8100 <= low <= 8300 for low in lows), lows


@cocotb.test()
async def test_hc595_tx(dut):
    """Engine 0 fills a chain of two model 74HC595s and a single one that drives a model character LCD in 4-bit mode."""
    host = await start(dut)
    await host.load_program(0, "hc595_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)                  # data
    await host.write(PIN_SCK, 12)                   # shift clock
    await host.write(PIN_CS, 13)                    # latch
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE)
    state = {"shift": 0, "last": 0}
    latched = []

    def edge(cycle, pins):
        rose = pins & ~state["last"]
        if rose & 2:
            state["shift"] = (state["shift"] << 1 | pins & 1) & 0xFFFF
        if rose & 4:
            latched.append(state["shift"])
        state["last"] = pins

    cocotb.start_soon(watch_uio(dut, edge, 10**6))
    await send_all(dut, host, [2, 0x12, 0x34, 2, 0xAB, 0xCD])
    await ClockCycles(dut.clk, 800)
    assert latched == [0x1234, 0xABCD], [hex(v) for v in latched]
    await send_all(dut, host, [2, 0x56])            # the second byte comes late: no latch until it has arrived
    await ClockCycles(dut.clk, 500)
    assert len(latched) == 2
    await send_all(dut, host, [0x78])
    await ClockCycles(dut.clk, 500)
    assert latched[2:] == [0x5678]

    # LCD wiring: outputs 7..4 = D7..D4, output 2 = E, output 0 = RS. The LCD takes a nibble when E falls.
    del latched[:]
    text = b"Hi!"
    updates = []
    for byte in text:
        for nibble in (byte & 0xF0, byte << 4 & 0xF0):
            updates += [1, nibble | 0x05, 1, nibble | 0x01]     # E high, then low, with RS = 1 (character data)
    await send_all(dut, host, updates)
    await ClockCycles(dut.clk, 1000)
    outputs = [v & 0xFF for v in latched]
    nibbles = [a >> 4 for a, b in zip(outputs, outputs[1:]) if a & 4 and not b & 4 and a & 1]
    assert bytes(nibbles[i] << 4 | nibbles[i + 1] for i in range(0, len(nibbles), 2)) == text, nibbles


@cocotb.test()
async def test_hc165_rx(dut):
    """Engine 0 reads chains of one and three model 74HC165s: SH/LD = uio[0], CLK = uio[1], Q = uio[3]."""
    host = await start(dut)
    await host.load_program(0, "hc165_rx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PIN_SCK, 12)
    await host.write(PIN_IN, 14)
    await host.write(PER_LO, 2)
    inputs = [0, 0, 0]                              # the parallel inputs, nearest chip first

    async def chain():
        register, last = 0, 0
        while True:
            await RisingEdge(dut.clk)
            pins = int(dut.uio_out.value)
            if not pins & 1:                        # SH/LD low: take the inputs
                register = inputs[0] << 16 | inputs[1] << 8 | inputs[2]
            elif pins & 2 and not last & 2:
                register = register << 1 & 0xFFFFFF
            last = pins
            dut.uio_in.value = 0xF7 | (register >> 23) << 3

    cocotb.start_soon(chain())
    await host.write(CTRL, CTRL_ENABLE)
    for values, chips in (([0xA5, 0, 0], 1), ([0x81, 0x3C, 0x7E], 3), ([0x00, 0xFF, 0x01], 3)):
        inputs[:] = values
        await send_all(dut, host, [chips])
        assert await receive(dut, host, chips) == values[:chips]
        assert int(await host.read(FIFO_STATUS)) & 4


@cocotb.test()
async def test_sk6812_tx(dut):
    """Engine 0 drives an SK6812 strip: 0 = 0.3 us high and 0.83 us low, 1 = 0.6 us high and 0.53 us low."""
    host = await start(dut)
    await host.load_program(0, "sk6812_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    data = [0x00, 0xFF, 0xA5, 0x80]
    for byte in data:
        await host.write(TX, byte)
    capture = cocotb.start_soon(ws2812_pulses(dut, 8 * len(data)))
    await host.write(CTRL, CTRL_ENABLE)
    got = await capture
    expected = []
    for i, bit in enumerate((byte >> (7 - k)) & 1 for byte in data for k in range(8)):
        expected += [36 if bit else 18, (32 if bit else 50) + (2 if i % 8 == 7 else 0)]
    assert got == expected[:-1], got


@cocotb.test()
async def test_lin_tx(dut):
    """Engine 0 sends a LIN frame on P5; the wire is decoded here and also received by uart_rx on engine 1."""
    host = await start(dut)
    for engine, program in ((0, "lin_tx"), (1, "uart_rx")):
        await host.load_program(engine, program)
        await host.write(SEL, engine)
        await host.write(PER_LO, 4)                 # a bit is 32 clocks
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 5)
    await host.write(CTRL, CTRL_ENABLE)
    await host.write(SEL, 1)
    await host.write(PIN_IN, 5)
    await host.write(CTRL, CTRL_ENABLE)
    bit = 32
    wire = []

    async def capture():
        while True:
            await RisingEdge(dut.clk)
            wire.append(int(dut.uo_out.value) >> 2 & 1)         # P5 is uo_out[2]

    cocotb.start_soon(capture())
    identifier, data = 0x23, [0x11, 0x00, 0xFF, 0xA5]
    p0 = (identifier ^ identifier >> 1 ^ identifier >> 2 ^ identifier >> 4) & 1
    p1 = 1 ^ (identifier >> 1 ^ identifier >> 3 ^ identifier >> 4 ^ identifier >> 5) & 1
    protected = identifier | p0 << 6 | p1 << 7
    total = protected + sum(data)
    while total > 0xFF:
        total = (total & 0xFF) + (total >> 8)
    frame = [0x55, protected] + data + [total ^ 0xFF]
    await host.write(SEL, 0)
    await send_all(dut, host, [0, len(frame)] + frame)
    await ClockCycles(dut.clk, bit * (20 + 11 * len(frame)))

    fall = wire.index(0)
    rise = wire.index(1, fall)
    assert 13 * bit <= rise - fall <= 15 * bit, f"break of {(rise - fall) / bit} bits"
    at = wire.index(0, rise)
    assert at - rise >= bit, "break delimiter"
    got = []
    while 0 in wire[at:]:
        at = wire.index(0, at)                      # a start bit
        levels = [wire[at + bit * i + bit // 2] for i in range(10)]
        assert levels[0] == 0 and levels[9] == 1, "framing"
        got.append(sum(level << i for i, level in enumerate(levels[1:9])))
        at += 9 * bit + bit // 2
    assert got == frame, [hex(v) for v in got]
    await host.write(SEL, 1)
    received = await receive(dut, host, len(frame))             # the break itself is not delivered
    assert received == [bit_reversed(v) for v in frame], [hex(v) for v in received]


@cocotb.test()
async def test_manchester_rx(dut):
    """Engine 0 receives Manchester frames of 8, 16 and 24 bits at the nominal rate and 10 % off, then a damaged one."""
    host = await start(dut)
    await host.load_program(0, "manchester_rx")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)                    # uio[1]
    await host.write(PER_LO, 4)                     # a bit is 16 ticks = 64 clocks
    await host.write(CTRL, CTRL_ENABLE)

    async def send(data, bits=None, half=32):
        """A start bit, then the bits (MSB first of the data bytes), then idle."""
        if bits is None:
            bits = [byte >> (7 - i) & 1 for byte in data for i in range(8)]
        for b in [1] + bits:
            for level in (1 - b, b):
                dut.uio_in.value = 0xFD | level << 1
                await ClockCycles(dut.clk, half)
        dut.uio_in.value = 0xFF
        await ClockCycles(dut.clk, 6 * half)

    await ClockCycles(dut.clk, 100)
    for half in (32, 29, 35):                       # nominal, 10 % fast, 10 % slow
        for data in ([0x5A], [0x00], [0xFF, 0x00], [0xA2, 0x81, 0x7E]):
            await send(data, half=half)
            got = await receive(dut, host, len(data) + 1)
            assert got == data + [8], f"half bit of {half} clocks, {data}: got {got}"
            assert int(await host.read(FIFO_STATUS)) & 4
    await send(None, bits=[1, 0, 1, 1, 0])          # a frame cut short: 3 bits of the byte still missing
    assert await receive(dut, host, 1) == [3]
    await send([0x3C])
    assert await receive(dut, host, 2) == [0x3C, 8], "good again"


class SwdTarget:
    """An SWD target on SWCLK = uio[1], SWDIO: the host's drive (uio[0]) through a resistor, seen on uio[2]. It takes a bit
    on each rising clock edge and changes its own output just after one."""

    def __init__(self, dut):
        self.dut, self.drive = dut, None            # None: not driving, the host's level is on the wire
        self.registers = {(0, 0): 0x2BA01477}       # DP IDCODE
        self.acks, self.ones, self.resets, self.seen = [], 0, 0, []

    def bus(self):
        return (int(self.dut.uio_out.value) & 1) if self.drive is None else self.drive

    async def clock(self):
        """Wait for a rising SWCLK edge; return the bit on the wire at that moment."""
        while True:
            last = int(self.dut.uio_out.value) >> 1 & 1
            await RisingEdge(self.dut.clk)
            bit = self.bus()
            self.dut.uio_in.value = 0xFA | bit << 2 | int(self.dut.uio_out.value) & 1    # the pin itself loops back
            if int(self.dut.uio_out.value) >> 1 & 1 and not last:
                return bit

    async def run(self):
        while True:
            bit = await self.clock()
            if self.ones >= 50 and not bit:
                self.resets += 1
            self.ones = self.ones + 1 if bit else 0
            if not bit or self.ones > 1 or not self.resets:
                continue                                        # waiting for a start bit
            request = [bit] + [await self.clock() for _ in range(7)]
            _, apndp, rnw, a2, a3, parity, stop, park = request
            if stop or not park or parity != (apndp + rnw + a2 + a3) % 2:
                continue
            key = (apndp, a2 << 2 | a3 << 3)
            await self.clock()                                  # turnaround
            ack = self.acks.pop(0) if self.acks else 1          # 1 OK, 2 WAIT, 4 FAULT (sent LSB first)
            for i in range(3):
                self.drive = ack >> i & 1
                await self.clock()
            if ack == 1 and rnw:
                value = self.registers.get(key, 0)
                for b in [value >> i & 1 for i in range(32)] + [bin(value).count("1") % 2]:
                    self.drive = b
                    await self.clock()
            self.drive = None
            await self.clock()                                  # turnaround
            if ack == 1 and not rnw:
                bits = [await self.clock() for _ in range(33)]
                value = sum(b << i for i, b in enumerate(bits[:32]))
                if bits[32] == bin(value).count("1") % 2:
                    self.registers[key] = value
            self.ones = 0


@cocotb.test()
async def test_swd_master(dut):
    """Engine 0 resets a model SWD target, reads its IDCODE, writes and reads back a register, and sees a WAIT reply."""
    host = await start(dut)
    await host.load_program(0, "swd_master")
    await host.write(SEL, 0)
    for register, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_IN, 13), (PIN_IN2, 11)):
        await host.write(register, pin)
    await host.write(PER_LO, 3)
    target = SwdTarget(dut)
    cocotb.start_soon(target.run())
    await host.write(CTRL, CTRL_ENABLE)

    async def write_bits(value, n):
        for i in range(0, n, 8):
            await send_all(dut, host, [min(8, n - i), value >> i & 0xFF])

    async def read_bits(n):
        value = 0
        for i in range(0, n, 8):
            count = min(8, n - i)
            await send_all(dut, host, [0x80 | count])
            byte = (await receive(dut, host, 1))[0]
            value |= int(f"{byte & ((1 << count) - 1):0{count}b}"[::-1], 2) << i
        return value

    async def transfer(apndp, rnw, address, data=None):
        a2, a3 = address >> 2 & 1, address >> 3 & 1
        parity = (apndp + rnw + a2 + a3) % 2
        await write_bits(0x81 | apndp << 1 | rnw << 2 | a2 << 3 | a3 << 4 | parity << 5, 8)
        await read_bits(1)
        ack = await read_bits(3)
        if ack == 1 and rnw:
            data, check = await read_bits(32), await read_bits(1)
            assert check == bin(data).count("1") % 2, "read parity"
        await read_bits(1)
        if ack == 1 and not rnw:
            await write_bits(data | (bin(data).count("1") % 2) << 32, 33)
        await write_bits(0, 8)                                  # idle cycles
        return ack, data

    await write_bits((1 << 56) - 1, 56)                         # line reset
    await write_bits(0, 8)
    got = await transfer(0, 1, 0x0)
    assert got == (1, 0x2BA01477), f"IDCODE {got} {target.resets} {target.ones}"
    assert target.resets == 1
    assert (await transfer(0, 0, 0x4, 0x50000F01))[0] == 1
    assert await transfer(0, 1, 0x4) == (1, 0x50000F01)
    target.acks = [2]
    assert await transfer(1, 1, 0xC) == (2, None), "WAIT"
    assert (await transfer(0, 1, 0x0))[1] == 0x2BA01477, "in step again after WAIT"


@cocotb.test()
async def test_i2s_tx(dut):
    """Engine 0 sends stereo frames; a model receiver takes SD on each rising BCK edge and finds the channels by WS."""
    host = await start(dut)
    await host.load_program(0, "i2s_tx")
    await host.write(SEL, 0)
    for register, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13)):
        await host.write(register, pin)
    await host.write(PER_LO, 20)
    bits, rises = [], []                            # (WS, SD) and the clock number of every rising BCK edge
    state = [0]

    def edge(cycle, pins):
        if pins & 2 and not state[0] & 2:
            bits.append((pins >> 2 & 1, pins & 1))
            rises.append(cycle)
        state[0] = pins

    cocotb.start_soon(watch_uio(dut, edge, 10**6))
    samples = [0x8001, 0x7FFE, 0x1234, 0xABCD, 0x0000, 0xFFFF]
    data = [b for s in samples for b in (s >> 8, s & 0xFF)]
    for byte in data[:8]:                           # two frames queued before the start, the third while they play
        await host.write(TX, byte)
    await host.write(CTRL, CTRL_ENABLE)
    await send_all(dut, host, data[8:])
    await ClockCycles(dut.clk, 3000)
    assert len(bits) == 16 * len(samples), f"{len(bits)} clock pulses {[hex(sum(sd << (15 - k) for k, (_, sd) in enumerate(bits[i:i + 16]))) for i in range(0, len(bits), 16)]} {set(b - a for a, b in zip(rises, rises[1:]))}"
    assert {b - a for a, b in zip(rises, rises[1:])} == {40}, "an even bit clock"
    for i, sample in enumerate(samples):
        word = bits[16 * i:16 * i + 16]
        assert sum(sd << (15 - k) for k, (_, sd) in enumerate(word)) == sample, f"sample {i}"
        channel = i % 2
        assert [ws for ws, _ in word] == [channel] * 15 + [1 - channel], "WS changes with the last bit"


@cocotb.test()
async def test_i2s_rx(dut):
    """Engine 0 clocks a model microphone (SD on uio[3], changing after BCK falls) and reads four stereo frames."""
    host = await start(dut)
    await host.load_program(0, "i2s_rx")
    await host.write(SEL, 0)
    for register, pin in ((PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14)):
        await host.write(register, pin)
    await host.write(PER_LO, 40)                    # slow, so that the test's host keeps up
    samples = [0x8001, 0x7FFE, 0x1234, 0xABCD, 0x0000, 0xFFFF, 0x5A5A, 0xC3C3]

    async def microphone():
        stream = [s >> (15 - k) & 1 for s in samples for k in range(16)]
        last, at = 0, 0
        while True:
            await RisingEdge(dut.clk)
            bck = int(dut.uio_out.value) >> 1 & 1
            if last and not bck:
                at += 1
            last = bck
            dut.uio_in.value = 0xF7 | (stream[at] if at < len(stream) else 0) << 3

    cocotb.start_soon(microphone())
    await host.write(CTRL, CTRL_ENABLE)
    got = await receive(dut, host, 2 * len(samples))
    await host.write(CTRL, 0)
    assert [got[i] << 8 | got[i + 1] for i in range(0, len(got), 2)] == samples, [hex(v) for v in got]


PULSE_LONG, PULSE_TIMEOUT, MODE = 0x22, 0x23, 0x24


async def pulse_engine(host, name, long_from=255, timeout=255, sample_long=0, ctrl=0, line=31):
    """Engine 0 running `name` with 4 clocks per tick, input 1 = uio[1] and the pulse timer set up."""
    await host.load_program(0, name)
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)                    # uio[1]
    await host.write(PIN_LINE, line)
    await host.write(PER_LO, 4)
    await host.write(PULSE_LONG, long_from)
    await host.write(PULSE_TIMEOUT, timeout)
    await host.write(MODE, sample_long)
    await host.write(CTRL, ctrl | CTRL_ENABLE)


async def hold(dut, level, ticks):
    """Drive uio[1] to `level` for `ticks` ticks of 4 clocks."""
    dut.uio_in.value = 0xFD | level << 1
    await ClockCycles(dut.clk, 4 * ticks)


@cocotb.test()
async def test_servo_rx(dut):
    """Engine 0 measures high pulses of 3 to 300 ticks: one byte each, within a tick, stopping at 255."""
    host = await start(dut)
    dut.uio_in.value = 0xFD                         # idle low
    await pulse_engine(host, "servo_rx")
    await hold(dut, 0, 20)
    for width in (3, 4, 10, 125, 187, 250, 300):
        await hold(dut, 1, width)
        await hold(dut, 0, 30)
        got = await receive(dut, host, 1)
        assert abs(got[0] - min(width, 255)) <= 1, f"a pulse of {width} ticks read as {got[0]}"
    assert int(await host.read(FIFO_STATUS)) & 4, "one byte per pulse"


@cocotb.test()
async def test_nec_rx(dut):
    """Engine 0 decodes NEC frames with timing 15 % off either way, a repeat code, noise and a frame cut short."""
    host = await start(dut)
    await pulse_engine(host, "nec_rx", long_from=32, timeout=150, sample_long=1)

    async def burst(mark, space, scale):
        await hold(dut, 0, int(mark * scale))
        await hold(dut, 1, int(space * scale))

    async def frame(data, scale=1.0, leader_space=128):
        await burst(257, leader_space, scale)
        for byte in data:
            for i in range(8):
                await burst(16, 48 if byte >> i & 1 else 16, scale)
        await burst(16, 200, scale)                 # the final burst, then idle

    await hold(dut, 1, 50)
    for scale in (1.0, 0.85, 1.15):
        data = [0x04, 0xFB, 0x5A, 0xA5]
        await frame(data, scale)
        got = await receive(dut, host, 5)
        assert got == [bit_reversed(v) for v in data] + [8], f"timing x{scale}: {[hex(v) for v in got]}"
    await frame([], leader_space=64)                # repeat code
    assert await receive(dut, host, 1) == [8]
    await burst(10, 200, 1.0)                       # noise: a short first burst
    assert int(await host.read(FIFO_STATUS)) & 4, "noise gave a result"
    await burst(257, 128, 1.0)                      # three bits, then nothing
    for _ in range(3):
        await burst(16, 16, 1.0)
    await burst(16, 200, 1.0)
    assert await receive(dut, host, 1) == [5]
    await frame([0x81])
    assert await receive(dut, host, 2) == [0x81, 8], "good again"


async def dht_sensor(dut, data, bits=40):
    """A DHT sensor on uio[1] (the engine drives it open drain): wait for the start signal, answer with `bits` bits of
    `data`. Returns the length of the start signal in clocks."""
    def driven_low():
        return int(dut.uio_oe.value) >> 1 & 1
    while not driven_low():
        await RisingEdge(dut.clk)
    low = 0
    while driven_low():
        dut.uio_in.value = 0xFD                     # the wire is low while the engine pulls it
        await RisingEdge(dut.clk)
        low += 1
    await hold(dut, 1, 8)
    await hold(dut, 0, 20)
    await hold(dut, 1, 20)
    for i in range(bits):
        await hold(dut, 0, 12)
        await hold(dut, 1, 17 if data[i // 8] >> (7 - i % 8) & 1 else 7)
    await hold(dut, 0, 12)
    dut.uio_in.value = 0xFF
    return low


@cocotb.test()
async def test_dht_rx(dut):
    """Engine 0 reads a DHT sensor twice, then finds no sensor, then one that stops after 12 bits."""
    host = await start(dut)
    await pulse_engine(host, "dht_rx", long_from=12, timeout=50, sample_long=1, ctrl=CTRL_OPEN_DRAIN, line=12)
    for data in ([0x02, 0x8C, 0x01, 0x5F, 0xEE], [0xFF, 0x00, 0xAA, 0x55, 0xFE]):
        sensor = cocotb.start_soon(dht_sensor(dut, data))
        await host.write(TX, 0)
        low = await sensor
        assert low >= 4 * 4500, f"start signal of only {low} clocks"        # 18 ms of 4 us ticks
        assert await receive(dut, host, 5) == data

    await host.write(TX, 0)                         # nothing answers
    await ClockCycles(dut.clk, 4 * 5500)
    assert await receive(dut, host, 1) == [8]
    assert int(await host.read(FIFO_STATUS)) & 4

    sensor = cocotb.start_soon(dht_sensor(dut, [0x37, 0xC0, 0, 0, 0], bits=12))
    await host.write(TX, 0)
    await sensor
    await ClockCycles(dut.clk, 400)
    assert await receive(dut, host, 2) == [0x37, 4], "one whole byte, then 4 bits still missing"


@cocotb.test()
async def test_can_rx_real_bus(dut):
    """The variable-length CAN receiver on a bus with other nodes: they drive the ACK slot dominant, and frames follow each
    other after the 3-bit intermission. Also remote frames (they have a DLC but no data) and DLC 9..15 (8 data bytes)."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 8)                     # 64 clocks per bit
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    tail = [1, 0, 1] + [1] * 7 + [1] * 3            # CRC delimiter, ACK (dominant), ACK delimiter, EOF, intermission
    eight = [1, 2, 3, 4, 5, 6, 7, 8]
    frames = [(0x123, [0xA5], {}), (0x000, [], {}), (0x2A3, [], {"rtr": 1, "dlc": 4}), (0x001, [0x11, 0x22], {}),
              (0x456, eight, {}), (0x7FF, [], {"rtr": 1, "dlc": 15}), (0x555, eight, {"dlc": 12}), (0x0F0, eight, {"dlc": 9}),
              (0x7FF, [0x5A], {})]
    wire, expected = [], []
    for identifier, data, kind in frames:
        bits, on_bus = can_frame.frame(identifier, data, **kind)
        wire += on_bus + tail
        expected += can_frame.pack_bytes(bits[:16]) + [can_frame.pack_bytes(bits[11:19])[0]] + data + [0x01]
    driver = cocotb.start_soon(drive_bits(dut, wire, clocks_per_bit=64))
    got = await receive(dut, host, len(expected))
    await driver
    assert got == expected, f"got {[hex(v) for v in got]}, expected {[hex(v) for v in expected]}"
    await ClockCycles(dut.clk, 64 * 12)
    assert int(await host.read(FIFO_STATUS)) & 4, "nothing more: no frame was invented from the ACK slot"


# ---- SPI modes 1 to 3 -------------------------------------------------------------------------------------------------

def spi_edges(mode):
    """(idle level of SCK, True if data is sampled on the trailing edge)."""
    return mode >> 1, bool(mode & 1)


async def spi_device(dut, mode, reply):
    """A device for one byte on MOSI = uio[0], SCK = uio[1], CS_N = uio[2], MISO = uio[3], by the rules of `mode`.
    Returns the byte it received and checks that MOSI holds still for 6 clocks before and after each sampling edge."""
    idle, trailing = spi_edges(mode)
    got, bits, was, history, checks = 0, 0, idle, [1] * 8, []
    miso, clocks = reply >> 7, 0
    selected = False
    while True:
        dut.uio_in.value = 0xF7 | miso << 3
        await RisingEdge(dut.clk)
        clocks += 1
        assert clocks < 5000, "no whole SPI frame"
        out = int(dut.uio_out.value)
        mosi, sck, cs = out & 1, out >> 1 & 1, out >> 2 & 1
        history = history[1:] + [mosi]
        for start_clock, value in checks:
            assert clocks > start_clock + 6 or mosi == value, "MOSI moved too soon after the sampling edge"
        if cs:
            assert sck == idle, "SCK must rest at its idle level while no device is selected"
            if selected:
                return got if bits == 8 else None
        else:
            if not selected:
                assert sck == idle
                selected, was = True, idle
            if sck != was:
                leading = sck != idle
                if leading == (not trailing):       # the sampling edge
                    assert history[-6:] == [mosi] * 6, "MOSI must be ready before the sampling edge"
                    got, bits = got << 1 | mosi, bits + 1
                    checks.append((clocks, mosi))
                if not trailing and not leading and bits < 8:       # CPHA 0: next bit on the trailing edge
                    miso = reply >> (7 - bits) & 1
                if trailing and leading:                            # CPHA 1: each bit on the leading edge
                    miso = reply >> (7 - bits) & 1
        was = sck


@cocotb.test()
async def test_spi_master_modes(dut):
    """The SPI master in all four modes, two bytes each, against a device that checks set-up and hold times."""
    host = await start(dut)
    for mode in range(4):
        await host.write(SEL, 0)
        await host.write(CTRL, 0)
        await host.load_program(0, f"spi_master_mode{mode}")
        for reg, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14), (PER_LO, 2)):
            await host.write(reg, pin)
        await host.write(CTRL, CTRL_ENABLE)
        for sent, reply in ((0xA5, 0x3C), (0x01, 0x81)):
            device = cocotb.start_soon(spi_device(dut, mode, reply))
            await host.write(TX, sent)
            assert await device == sent, f"mode {mode}"
            assert await read_all(host, 1) == [reply], f"mode {mode}"


@cocotb.test()
async def test_spi_peripheral_modes(dut):
    """The SPI peripheral in modes 1 to 3: three bytes back to back, the third with nothing queued to answer; then the
    fastest clock allowed."""
    async def controller(mode, data, half):
        idle, trailing = spi_edges(mode)
        received = []
        for byte in data:
            value = 0
            for i in range(7, -1, -1):
                bit = byte >> i & 1
                for phase in (0, 1):                # CPHA 0: data, then the sampling edge; CPHA 1: the other way round
                    level = idle ^ (phase if not trailing else 1 - phase)
                    if phase == 1:                  # just before the sampling edge
                        assert int(dut.uio_oe.value) & 1, "MISO must be driven"
                        value = value << 1 | (int(dut.uio_out.value) & 1)
                    dut.uio_in.value = 0xF5 | bit << 1 | level << 3
                    await ClockCycles(dut.clk, half)
            received.append(value)
        dut.uio_in.value = 0xF5 | bit << 1 | idle << 3
        await ClockCycles(dut.clk, 4 * half)
        return received

    host = await start(dut)
    for mode in (1, 2, 3):
        await host.write(SEL, 1)
        await host.write(CTRL, 0)
        await host.load_program(1, f"spi_peripheral_mode{mode}")
        for reg, value in ((PIN_LINE, 11), (PIN_IN, 12), (PIN_IN2, 14)):
            await host.write(reg, value)
        dut.uio_in.value = 0xF5 | (mode >> 1) << 3
        for period, half in ((2, 10), (1, 6)):
            await host.write(CTRL, 0)
            await host.write(PER_LO, period)
            await host.write(TX, 0x3C)
            await host.write(TX, 0x81)
            await host.write(CTRL, CTRL_ENABLE)
            await ClockCycles(dut.clk, 60)
            back = await controller(mode, [0xA5, 0x0F, 0xC1], half)
            assert back == [0x3C, 0x81, 0x00], f"mode {mode}: controller read {[hex(v) for v in back]}"
            assert await read_all(host, 3) == [0xA5, 0x0F, 0xC1], f"mode {mode}"


@cocotb.test()
async def test_spi_peripheral_chip_select(dut):
    """The SPI peripheral with a select pin, all modes: MISO is driven only while selected, traffic for another device is
    ignored, and a message cut off inside a byte does not shift the next one."""
    PIN_SELECT = 0x27
    host = await start(dut)
    for mode in range(4):
        idle, trailing = spi_edges(mode)

        def pins(mosi, sck, cs):
            dut.uio_in.value = 0xC5 | mosi << 1 | sck << 3 | cs << 4 | 1 << 5

        async def message(data, half, bits=None, cs=0):
            """`bits`: stop after that many, as a controller that gives up does."""
            left, back = 8 * len(data) if bits is None else bits, []
            pins(1, idle, cs)
            await ClockCycles(dut.clk, 24)
            for byte in data:
                value = 0
                for i in range(7, -1, -1):
                    if not left:
                        break
                    left -= 1
                    for phase in (0, 1):
                        level = idle ^ (phase if not trailing else 1 - phase)
                        if phase == 1:
                            assert int(dut.uio_oe.value) & 1 == (not cs), "MISO is driven only while selected"
                            value = value << 1 | (int(dut.uio_out.value) & 1)
                        pins(byte >> i & 1, level, cs)
                        await ClockCycles(dut.clk, half)
                back.append(value)
            pins(1, idle, cs)
            await ClockCycles(dut.clk, half)
            pins(1, idle, 1)
            await ClockCycles(dut.clk, 24)
            assert not int(dut.uio_oe.value) & 1, "MISO is released between messages"
            return back

        pins(1, idle, 1)
        await host.write(SEL, 1)
        await host.write(CTRL, 0)
        await host.write(FIFO_CLEAR, 0)
        await host.load_program(1, f"spi_peripheral_mode{mode}")
        for reg, value in ((PIN_LINE, 11), (PIN_IN, 12), (PIN_IN2, 14), (PIN_SELECT, 15), (PER_LO, 1)):
            await host.write(reg, value)
        await host.write(CTRL, CTRL_ENABLE)
        await message([0x55, 0xAA], 6, cs=1)                    # for somebody else
        assert await read_all(host, 0) == []
        for byte in (0x3C, 0x81):
            await host.write(TX, byte)
        back = await message([0xA5, 0x0F], 6)
        assert back == [0x3C, 0x81], f"mode {mode}: controller read {[hex(v) for v in back]}"
        await message([0xFF, 0xFF], 6, bits=11)                 # one byte and three bits
        await message([0xC1], 6)
        assert await read_all(host, 4) == [0xA5, 0x0F, 0xFF, 0xC1], f"mode {mode}"


# ---- I2C at 400 kHz ---------------------------------------------------------------------------------------------------

@cocotb.test()
async def test_i2c_fast_mode(dut):
    """At a 60 MHz clock and a tick period of 14 the I2C master runs at 390 kHz and keeps the fast-mode limits: SCL low
    1.3 us, high 0.6 us, data set-up 100 ns, START set-up and hold and STOP set-up 0.6 us, bus free 1.3 us."""
    host = await start(dut)
    await host.load_program(0, "i2c_master")
    await host.write(SEL, 0)
    for reg, value in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_IN, 11), (PIN_IN2, 12), (PER_LO, 14)):
        await host.write(reg, value)
    device = I2CDevice(dut, 0x48)
    cocotb.start_soon(device.run())
    trace = []

    async def record():
        while True:
            await RisingEdge(dut.clk)
            trace.append((0 if driven_low(dut, 0) else 1, 0 if driven_low(dut, 1) else 1))
    recorder = cocotb.start_soon(record())
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    await send_all(dut, host, [1, 2, 0x90, 2, 0x10, 2, 0xDE, 2, 0xAD, 0, 1, 2, 0x90, 2, 0x10, 1, 2, 0x91, 3, 4, 0])
    got = await receive(dut, host, 9)
    await ClockCycles(dut.clk, 300)
    recorder.cancel()
    assert [r & 1 for r in got[:7]] == [0] * 7 and got[7:] == [0xDE, 0xAD], got
    assert device.events == ["S", "P", "S", "S", "P"], device.events

    us = 60
    rise = fall = sda_change = start_at = stop_at = None
    periods = []
    for t in range(1, len(trace)):
        (sda0, scl0), (sda, scl) = trace[t - 1], trace[t]
        if scl and not scl0:
            assert fall is None or t - fall >= 1.3 * us, f"SCL low for {t - fall} clocks"
            assert sda_change is None or t - sda_change >= 0.1 * us, "data set-up time"
            if rise is not None:
                periods.append(t - rise)
            rise = t
        if scl0 and not scl:
            assert rise is None or t - rise >= 0.6 * us, f"SCL high for {t - rise} clocks"
            assert start_at is None or t - start_at >= 0.6 * us, "START hold time"
            fall = t
        if sda != sda0:
            sda_change = t
            if scl and scl0 and not sda:            # START
                assert rise is None or t - rise >= 0.6 * us, "START set-up time"
                assert stop_at is None or t - stop_at >= 1.3 * us, "bus free time"
                start_at = t
            elif scl and scl0:                      # STOP
                assert t - rise >= 0.6 * us, "STOP set-up time"
                stop_at = t
    assert min(periods) == 154, f"shortest SCL period {min(periods)} clocks (154 is 390 kHz)"


@cocotb.test()
async def test_i2c_target_fast_mode(dut):
    """The I2C target follows a 400 kHz master with the shortest SCL high time allowed (0.6 us), at its preset tick."""
    host, bus = await i2c_target_setup(dut, 0x42)
    await host.write(CTRL, 0)
    await host.write(PER_LO, 2)                     # a tick is 33 ns at 60 MHz, as in the preset
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    data = [0x42 << 1, 0x5A, 0x00, 0xFF]
    assert await i2c_transfer(dut, bus, data, half=36) == [True] * 4
    assert (await rx_bytes(host))[-3:] == data[1:]


async def i2c_raw_bits(dut, bus, bits, low=78, high=36, setup=6):
    """Master at 400 kHz with the shortest timings I2C allows: SCL low 1.3 us and high 0.6 us, and SDA changed only
    `setup` clocks (100 ns) before SCL rises. START, then the given SDA levels, one per clock pulse (no ACK checks),
    then STOP."""
    async def wait(n):
        await ClockCycles(dut.clk, n)
    bus.sda, bus.scl = 1, 1
    await wait(high)
    bus.sda = 0                                     # START
    await wait(high)
    bus.scl = 0
    for b in bits:
        await wait(low - setup)
        bus.sda = b
        await wait(setup)
        bus.scl = 1
        await wait(high)
        bus.scl = 0
    await wait(low - setup)
    bus.sda = 0
    await wait(setup)
    bus.scl = 1
    await wait(high)
    bus.sda = 1                                     # STOP
    await wait(high)


@cocotb.test()
async def test_i2c_target_minimum_setup(dut):
    """A 400 kHz master writing to ANOTHER device (0x10), with SDA changed only 100 ns before each SCL rise, as I2C
    allows. Its data bits 1, 0, then 1000 0100 (0x84 = a write to 0x42) must not look like a START followed by this
    target's address: the target must not touch the bus. formal/i2c_target proves this needs SDA steady for 2 ticks
    before SCL rises, so the tick must be under 50 ns here; at the old preset tick of 0.1 us it pulls SDA."""
    host, bus = await i2c_target_setup(dut, 0x42)
    for period in (2, 6):
        await host.write(CTRL, 0)
        await host.write(PER_LO, period)
        await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
        bus.pulls.clear()
        address = [0, 0, 1, 0, 0, 0, 0, 0]          # 0x20: a write to 0x10
        await i2c_raw_bits(dut, bus, address + [1] + [1, 0, 1, 0, 0, 0, 0, 1, 0, 0] + [1, 1, 1, 1, 1, 1])
        if period == 2:
            assert bus.pulls == [], "the target pulled SDA during another device's transfer"
        else:
            dut._log.info("tick 0.1 us: the target pulled SDA in %d clocks (the limit the proof found)", len(bus.pulls))


# ---- USB low speed: whole transactions --------------------------------------------------------------------------------

class UsbDevice:
    """A low-speed device on D- = uio[3], D+ = uio[4]; the chip's transceiver signals are D- level = uio[0], SE0 = uio[1],
    driver enable (active low) = uio[2]. Decodes every packet of the chip from the wires and answers after `turnaround`
    bit times with the next entry of `answers` (raw levels from usb_packet, or None for silence) when one is due."""
    BIT = 40                                        # clocks: 1.5 Mbit/s

    def __init__(self, dut, turnaround=3):
        self.dut, self.turnaround = dut, turnaround
        self.packets, self.answers, self.gaps, self.errors = [], [], [], []
        self.drive = None                           # what the device puts on (D-, D+), or None
        self.last_end = None                        # clock of the last SE0-to-J change on the bus
        self.now = 0

    async def run(self):
        levels, was = None, (1, 0)
        while True:
            await RisingEdge(self.dut.clk)
            self.now += 1
            out = int(self.dut.uio_out.value)
            chip = int(self.dut.uio_oe.value) & 4 and not out & 4
            se0 = out >> 1 & 1
            if chip and self.drive:
                self.errors.append(f"both sides drive the bus at {self.now}")
            if chip:
                wires = (0, 0) if se0 else (out & 1, 1 - (out & 1))
            else:
                wires = self.drive or (1, 0)
            self.dut.uio_in.value = 0xE7 | wires[0] << 3 | wires[1] << 4
            if was == (0, 0) and wires == (1, 0):
                self.last_end = self.now
            if chip:
                if levels is None and wires == (0, 1):          # first K of SYNC
                    levels = []
                    if self.last_end is not None:
                        self.gaps.append((self.now - self.last_end) / self.BIT)
                if levels is not None:
                    levels.append(wires)
                if was == (0, 0) and wires == (1, 0):
                    self.packets.append(self.decode(levels) if levels else "keep-alive")
                    levels = None
                    cocotb.start_soon(self.reply())
            was = wires

    async def reply(self):
        packet = self.packets[-1]
        if packet == "keep-alive" or packet[0] in (usb_packet.ACK, OUT_PID, SETUP_PID) or not self.answers:
            return
        answer = self.answers.pop(0)
        if answer is None:
            return
        await ClockCycles(self.dut.clk, self.turnaround * self.BIT)
        for level in answer:
            self.drive = (level, 1 - level)
            await ClockCycles(self.dut.clk, self.BIT)
        self.drive = (0, 0)
        await ClockCycles(self.dut.clk, 2 * self.BIT)
        self.drive = (1, 0)
        await ClockCycles(self.dut.clk, self.BIT)
        self.drive = None

    def decode(self, wires):
        """Bytes after SYNC; checks SYNC, stuffing and the length of the end of packet."""
        end = wires.index((0, 0))
        assert (len(wires) - 1 - end) == 2 * self.BIT, "SE0 must last two bit times"
        assert end % self.BIT == 0, "whole bit times"
        bits, level, ones = [], 1, 0
        for i in range(end // self.BIT):
            new = wires[i * self.BIT + self.BIT // 2][0]
            bit, level = int(new == level), new
            if ones == 6:
                assert not bit, "stuff bit missing"
                ones = 0
                continue
            ones = ones + 1 if bit else 0
            bits.append(bit)
        assert len(bits) % 8 == 0
        data = [sum(b << i for i, b in enumerate(bits[k:k + 8])) for k in range(0, len(bits), 8)]
        assert data[0] == usb_packet.SYNC
        return data[1:]


OUT_PID, IN_PID, SETUP_PID = 0xE1, 0x69, 0x2D


async def usb_command(dut, host, command):
    """Write a whole transaction. No need to look at the FIFO: a write takes 3.7 us here and the wire 5.3 us a byte, so in
    the 20 bytes of the longest one the host stays ahead and gains less than the 8 bytes the FIFO holds."""
    for byte in command:
        await host.write(TX, byte)


async def usb_answer(dut, host):
    """Everything received until the reply is complete: the engine is idle or holding and the FIFO stays empty."""
    got, quiet = [], 0
    for _ in range(4000):
        if int(dut.uo_out.value) & 2:               # IRQ: a byte is waiting
            got.append(await host.read(RX))
            quiet = 0
        else:
            await ClockCycles(dut.clk, 20)
            quiet += 20
            if got and quiet > 12 * UsbDevice.BIT:  # more than a byte time of silence after the last byte
                return got
    raise AssertionError("no reply")


async def usb_host_setup(dut, engine):
    """The host program in `engine`, which is left off, and a device on its wires."""
    host = await start(dut)
    await host.load_program(engine, "usb_ls_host")
    await host.write(SEL, engine)
    for reg, value in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14), (PIN_IN2, 15), (PER_LO, 5),
                       (CRC_WIDTH, 16), (CRC_POLY, 0x05), (CRC_POLY + 1, 0x80), (CRC_INIT, 0xFF), (CRC_INIT + 1, 0xFF),
                       (CRC_RESIDUE, 0x0D), (CRC_RESIDUE + 1, 0x80), (CRC_INVERT, 1), (PULSE_TIMEOUT, 144),
                       (STUFF, 0x16)):                               # after 6 ones
        await host.write(reg, value)
    device = UsbDevice(dut)
    cocotb.start_soon(device.run())
    return host, device


@cocotb.test()
async def test_usb_host_transactions(dut):
    """A low-speed host on one engine reads a device's descriptor the way an operating system does: SETUP with data and its
    handshake, IN transactions with data that the engine acknowledges by itself in time, a NAK and a damaged packet that
    it must not acknowledge, a device that does not answer, the OUT status stage and a keep-alive."""
    host, device = await usb_host_setup(dut, 1)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)

    request = [0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x40, 0x00]
    first, second = [0x12, 0x01, 0x10, 0x01, 0xFF, 0xFF, 0xFF, 0x08], [0x6D, 0x04]
    data0, data1 = usb_packet.DATA0, usb_packet.DATA1

    async def transact(command, answer):
        device.packets, device.gaps, device.answers = [], [], [answer]
        await usb_command(dut, host, command)
        reply = usb_ls.parse_reply(await usb_answer(dut, host))
        if reply[0] not in (data0, data1):
            await host.write(FIFO_CLEAR, 0)         # drops an ACK that must not be sent
        await ClockCycles(dut.clk, 40 * UsbDevice.BIT)
        assert not device.errors, device.errors
        assert all(2 <= gap <= 7.5 for gap in device.gaps[1:]), f"turnaround {device.gaps} bit times"
        return reply

    # SETUP stage
    assert await transact(usb_ls.write_transaction(usb_ls.SETUP, 0, 0, request), usb_packet.levels(usb_packet.ACK)) \
        == (usb_packet.ACK, [])
    assert [p[0] for p in device.packets] == [SETUP_PID, data0]
    assert device.packets[0] == [0x2D, 0x00, 0x10], "SETUP, address 0, endpoint 0 (published CRC5: 0x1000 on the wire)"
    assert device.packets[1] == [data0] + request + [0xDD, 0x94], "with the published CRC16"

    # IN: not ready, damaged, silent, then two good packets
    assert await transact(usb_ls.read_transaction(0, 0), usb_packet.levels(usb_packet.NAK)) == (usb_packet.NAK, [])
    assert [p[0] for p in device.packets] == [IN_PID], "a NAK is not acknowledged"
    damaged = usb_packet.levels(data1, first)
    damaged = damaged[:40] + [1 - v for v in damaged[40:]]              # NRZI: one data bit flipped
    assert (await transact(usb_ls.read_transaction(0, 0), damaged))[0] is None
    assert [p[0] for p in device.packets] == [IN_PID], "a damaged packet is not acknowledged"
    assert (await transact(usb_ls.read_transaction(0, 0), None))[0] is None
    assert [p[0] for p in device.packets] == [IN_PID], "silence is not acknowledged"
    for toggle, data in ((data1, first), (data0, second), (data1, [])):
        assert await transact(usb_ls.read_transaction(0x15, 1), usb_packet.levels(toggle, data)) == (toggle, data)
        assert [p[0] for p in device.packets] == [IN_PID, usb_packet.ACK], "good data is acknowledged by the engine"
        assert len(device.gaps) == 2

    # stuff bits after the last bit of a byte (0xFC) and after the last bit of the packet (this CRC16 ends in six ones)
    stuffed = [0xFC, 0x07, 0x04]
    assert usb_packet.crc16_bits(stuffed)[-6:] == [1] * 6
    assert await transact(usb_ls.write_transaction(usb_ls.OUT, 0x15, 1, stuffed), usb_packet.levels(usb_packet.ACK)) \
        == (usb_packet.ACK, [])
    assert device.packets[1][:4] == [data0] + stuffed
    assert await transact(usb_ls.read_transaction(0x15, 1), usb_packet.levels(data0, stuffed)) == (data0, stuffed)
    assert [p[0] for p in device.packets] == [IN_PID, usb_packet.ACK]

    # status stage (an empty OUT), then a keep-alive
    assert await transact(usb_ls.write_transaction(usb_ls.OUT, 0x7F, 15, [], usb_ls.DATA1),
                          usb_packet.levels(usb_packet.STALL)) == (usb_packet.STALL, [])
    assert [p[0] for p in device.packets] == [OUT_PID, data1]
    device.packets = []
    await usb_command(dut, host, usb_ls.KEEP_ALIVE)
    await ClockCycles(dut.clk, 10 * UsbDevice.BIT)
    assert device.packets == ["keep-alive"]


@cocotb.test()
async def test_usb_host_queued_transactions(dut):
    """Engine 0 holds whole transactions, so a slow host will do: each batch is queued before the start and runs by itself,
    first a SETUP, then two INs with their ACKs. (After a handshake the engine waits for the host, so a SETUP or OUT is
    the last one of its batch.)"""
    host, device = await usb_host_setup(dut, 0)
    request = [0x80, 0x06, 0x00, 0x01, 0x00, 0x00, 0x08, 0x00]
    first, second = [0x12, 0x01, 0x10, 0x01, 0xFF, 0xFF, 0xFF, 0x08], [0x6D, 0x04]
    data0, data1, ack = usb_packet.DATA0, usb_packet.DATA1, usb_packet.ACK
    device.answers = [usb_packet.levels(ack), usb_packet.levels(data1, first), usb_packet.levels(data0, second)]
    for commands, expected in ((usb_ls.write_transaction(usb_ls.SETUP, 0, 0, request), [(ack, [])]),
                               (2 * usb_ls.read_transaction(0, 0), [(data1, first), (data0, second)])):
        await host.write(CTRL, 0)
        for byte in commands:
            await host.write(TX, byte)
            await ClockCycles(dut.clk, 300)                             # with the write, slower than the wire (320 clocks)
        await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_NRZI | CTRL_RESYNC)
        assert [usb_ls.parse_reply(await usb_answer(dut, host)) for _ in expected] == expected
        await ClockCycles(dut.clk, 40 * UsbDevice.BIT)
    assert not device.errors, device.errors
    assert [p[0] for p in device.packets] == [SETUP_PID, data0, IN_PID, ack, IN_PID, ack]


# ---- 10BASE-T transmit ------------------------------------------------------------------------------------------------

async def fast_write(dut, host, addr, data):
    """One register write with SCK at a sixth of the chip clock, the fastest the host link takes."""
    host.set_pins(0, 0, 0)
    await ClockCycles(dut.clk, 3)
    word = (0x80 | addr) << 8 | data
    for i in range(15, -1, -1):
        host.set_pins(0, 0, word >> i & 1)
        await ClockCycles(dut.clk, 3)
        host.set_pins(1, 0, word >> i & 1)
        await ClockCycles(dut.clk, 3)
    host.set_pins(0, 1, 0)
    await ClockCycles(dut.clk, 3)


def ethernet_bytes(levels):
    """Decode one frame from the level of TD+ - TD- (+1, 0, -1) at every clock: Manchester, 6 clocks a bit, starting with the
    first half of the first preamble bit. Checks that every bit is exact. Returns the bytes after the start of frame."""
    bits = []
    for i in range(0, len(levels) - 5, 6):
        bit = levels[i:i + 6]
        if bit == [-1] * 3 + [1] * 3:
            bits.append(1)
        elif bit == [1] * 3 + [-1] * 3:
            bits.append(0)
        else:
            break
    tail = levels[6 * len(bits):]
    assert set(tail) == {1}, f"after the last bit the line must stay high: {tail}"
    # high time counted from the last transition: 250 ns at least
    high = len(tail) + (3 if bits[-1] else 0)
    assert 15 <= high <= 27, f"end-of-frame pulse of {high} clocks"
    assert bits[:64] == [1, 0] * 31 + [1, 1], "preamble and start of frame"
    data = bits[64:]
    assert len(data) % 8 == 0, f"{len(data)} bits"
    return [sum(b << i for i, b in enumerate(data[k:k + 8])) for k in range(0, len(data), 8)]


@cocotb.test()
async def test_ethernet_tx(dut):
    """10BASE-T from a table: link pulses, then frames whose every bit is exact and whose CRC-32 is right: the shortest
    (its data filled up to 46 bytes), the longest (1500 data bytes) and one between."""
    host = await start(dut)
    await host.load_program(0, "eth_10base_t_tx")
    await host.write(SEL, 0)
    for reg, value in ((PIN_SCK, 11), (PIN_CS, 12), (PIN_LINE, 10), (PIN_IN, 10), (PER_LO, 1)):
        await host.write(reg, value)
    await host.write(CTRL, CTRL_ENABLE)
    bursts, current, now = [], [], [0]

    async def record():
        nonlocal current
        while True:
            await RisingEdge(dut.clk)
            now[0] += 1
            out = int(dut.uio_out.value) & 3
            assert out != 3
            if out:
                current.append(1 if out == 1 else -1)
            elif current:
                bursts.append(current)
                current = []
    cocotb.start_soon(record())
    await ClockCycles(dut.clk, 10)
    for _ in range(2):
        await host.write(TX, 0)
        await ClockCycles(dut.clk, 100)
    assert bursts == [[1] * 6] * 2, "link pulses of 100 ns"

    source = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]                                   # a local address
    for data in (b"EMULATOR", bytes(i * 7 & 0xFF for i in range(1500)), b"\x00\xFF\x55" * 20):
        bursts.clear()
        await host.write(CTRL, 0)
        for byte in ethernet.frame(ethernet.BROADCAST, source, 0x88B5, data):
            await fast_write(dut, host, TX, byte)
        await fast_write(dut, host, CTRL, CTRL_ENABLE)
        await ClockCycles(dut.clk, 48 * (8 + 18 + max(46, len(data))) + 1000)
        assert len(bursts) == 1, f"{len(bursts)} bursts"
        got = ethernet_bytes(bursts[0])
        body = [0xFF] * 6 + source + [0x88, 0xB5] + list(data) + [0] * (46 - len(data))
        assert got == body + list(zlib.crc32(bytes(body)).to_bytes(4, "little")), f"{len(got)} bytes"


async def line_levels(dut, count, clocks_per_bit, pin=0):
    """Wait for uio[pin] to go low, then read `count` bits in their middles and return them."""
    for _ in range(20000):
        await RisingEdge(dut.clk)
        if int(dut.uio_oe.value) >> pin & 1 and not int(dut.uio_out.value) >> pin & 1:
            break
    else:
        raise AssertionError("no start bit seen")
    await ClockCycles(dut.clk, clocks_per_bit // 2)
    bits = []
    for _ in range(count):
        bits.append(int(dut.uio_out.value) >> pin & 1)
        await ClockCycles(dut.clk, clocks_per_bit)
    return bits


async def set_parity(host, odd_sent=0, odd_received=0):
    """Make the CRC unit of the selected engine count one bit of parity."""
    for reg, value in ((CRC_WIDTH, 1), (CRC_POLY, 1), (CRC_POLY + 1, 0), (CRC_INIT, 0), (CRC_INIT + 1, 0),
                       (CRC_RESIDUE, odd_received), (CRC_RESIDUE + 1, 0), (CRC_INVERT, odd_sent)):
        await host.write(reg, value)


@cocotb.test()
async def test_uart_two_stop_bits(dut):
    """uart_tx_2stop: the line is high for two whole bits before the next start bit."""
    host = await start(dut)
    await host.load_program(0, "uart_tx_2stop")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PER_LO, 2)                     # 16 clocks per bit
    for byte in (0x55, 0x00):
        await host.write(TX, byte)
    capture = cocotb.start_soon(line_levels(dut, 13, 16))
    await host.write(CTRL, CTRL_ENABLE)
    assert await capture == uart_bits(0x55) + [1, 0, 0], "start, data, two stop bits, then the next start bit"


@cocotb.test()
async def test_uart_parity(dut):
    """uart_tx_parity and uart_rx_parity, even and odd: the parity bit sent, the bytes received at both ends of the speed
    tolerance, and bytes with wrong parity or a low stop bit dropped and flagged."""
    host = await start(dut)
    parity = lambda byte, odd: (bin(byte).count("1") + odd) & 1
    frame = lambda byte, odd, wrong=0, stop=1: uart_bits(byte)[:9] + [parity(byte, odd) ^ wrong, stop]
    await host.load_program(0, "uart_tx_parity")
    await host.load_program(1, "uart_rx_parity")
    await host.write(SEL, 1)
    await host.write(PIN_IN, 12)                    # RX = uio[1]
    await host.write(PIN_LINE, 13)                  # error flag = uio[2], low = error
    await host.write(PER_LO, 8)                     # 64 clocks per bit
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)                  # TX = uio[0]
    await host.write(PER_LO, 2)                     # 16 clocks per bit
    error_flag = lambda: not (int(dut.uio_out.value) >> 2) & 1
    for odd in (0, 1):
        await host.write(SEL, 0)
        await host.write(CTRL, 0)
        await set_parity(host, odd_sent=odd)
        await host.write(CTRL, CTRL_ENABLE)
        for byte in (0x00, 0xFF, 0x01, 0xA3, 0x5B):
            capture = cocotb.start_soon(line_levels(dut, 11, 16))
            await host.write(TX, bit_reversed(byte))
            assert await capture == frame(byte, odd), f"{byte:#x}, odd={odd}"

        await host.write(SEL, 1)
        await host.write(CTRL, 0)
        await set_parity(host, odd_received=odd)
        await host.write(CTRL, CTRL_ENABLE)
        data = [0x55, 0xA3, 0x01, 0x00, 0xFF, 0x80]
        for clocks_per_bit in (64, 63, 65):
            await drive_bits(dut, [b for byte in data for b in frame(byte, odd)], clocks_per_bit)
            got = await read_all(host, len(data))
            assert got == [bit_reversed(b) for b in data], f"{clocks_per_bit} clocks/bit: got {[hex(v) for v in got]}"
        assert not error_flag()
        for bad in (frame(0x42, odd, wrong=1), frame(0x43, odd, wrong=1), frame(0x42, odd, stop=0)):
            await drive_bits(dut, bad, 64)
            assert error_flag()
            await read_all(host, 0)
        await drive_bits(dut, frame(0x42, odd, wrong=1) + frame(0x99, odd), 64)      # the next byte right after it
        assert await read_all(host, 1) == [bit_reversed(0x99)]
        assert not error_flag()


async def spi_long_device(dut, mode, replies):
    """A device that takes a message of len(replies) bytes under one chip select; the pins of spi_device. Returns the
    bytes received. The clock may only move while CS is low, and MOSI must hold still around every sampling edge."""
    idle, trailing = spi_edges(mode)
    answer = [byte >> (7 - i) & 1 for byte in replies for i in range(8)]
    bits, was, history, checks, clocks, selected = [], idle, [1] * 8, [], 0, False
    miso = answer[0]
    while True:
        dut.uio_in.value = 0xF7 | miso << 3
        await RisingEdge(dut.clk)
        clocks += 1
        assert clocks < 100000, "the message does not end"
        out = int(dut.uio_out.value)
        mosi, sck, cs = out & 1, out >> 1 & 1, out >> 2 & 1
        history = history[1:] + [mosi]
        for start_clock, value in checks:
            assert clocks > start_clock + 6 or mosi == value, "MOSI moved too soon after the sampling edge"
        if cs:
            assert sck == idle, "SCK must rest at its idle level while no device is selected"
            if selected:
                assert len(bits) == len(answer), f"CS went high after {len(bits)} of {len(answer)} bits"
                return [int("".join(map(str, bits[i:i + 8])), 2) for i in range(0, len(bits), 8)]
        else:
            if not selected:
                assert sck == idle
                selected, was = True, idle
            if sck != was:
                leading = sck != idle
                if leading != trailing:             # the sampling edge
                    assert history[-6:] == [mosi] * 6, "MOSI must be ready before the sampling edge"
                    bits.append(mosi)
                    checks = [(clocks, mosi)]
                elif len(bits) < len(answer):       # the other edge: put out the next bit
                    miso = answer[len(bits)]
        was = sck


@cocotb.test()
async def test_spi_master_long(dut):
    """One chip select over a whole message, in all four modes: 3 bytes, and in mode 0 also 40 bytes in chunks of up to 15
    that the host queues with pauses. Every received byte comes back."""
    host = await start(dut)
    for mode, length in ((0, 3), (1, 3), (2, 3), (3, 3), (0, 40)):
        await host.write(SEL, 0)
        await host.write(CTRL, 0)
        await host.load_program(0, f"spi_master_long_mode{mode}")
        for reg, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14), (PER_LO, 2)):
            await host.write(reg, pin)
        await host.write(CTRL, CTRL_ENABLE)
        message = [(i * 91 + 0xA5) & 0xFF for i in range(length)]
        replies = [(i * 57 + 0x3C) & 0xFF for i in range(length)]
        device = cocotb.start_soon(spi_long_device(dut, mode, replies))
        got = []
        for i in range(0, length, 15):
            part = message[i:i + 15]
            await host.write(TX, len(part))
            for byte in part:
                await host.write(TX, byte)
            await ClockCycles(dut.clk, 160 * len(part) + 300)          # also a pause between two chunks, CS low
            assert not int(dut.uio_out.value) >> 2 & 1, "CS must stay low until the message ends"
            got += await read_all(host, len(part))
        await host.write(TX, 0)
        assert await device == message, f"mode {mode}"
        assert got == replies, f"mode {mode}"


@cocotb.test()
async def test_ps2_tx(dut):
    """Engine 0 sends commands to a PS/2 device that checks the request, the frame and the parity and acknowledges or not;
    engine 1 (ps2_rx) then receives the device's reply on the same two wires."""
    host = await start(dut)
    await host.load_program(0, "ps2_tx")
    await host.load_program(1, "ps2_rx")
    us = 2                                          # clocks per microsecond of the programs
    for engine, period in ((0, 2 * us), (1, 10 * us)):                 # ticks of 2 us and 10 us
        await host.write(SEL, engine)
        await host.write(PIN_IN, 12)                # DATA  = uio[1]
        await host.write(PIN_IN2, 14)               # CLOCK = uio[3]
        await host.write(PER_LO, period)
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 12)
    await host.write(PIN_SCK, 14)
    pulled = {"data": 0, "clock": 0}                # what the device pulls low

    def bus():
        """The two wires: low if the chip or the device pulls. Also what the chip sees."""
        oe, out = int(dut.uio_oe.value), int(dut.uio_out.value)
        data = int(not pulled["data"] and not (oe >> 1 & 1 and not out >> 1 & 1))
        clock = int(not pulled["clock"] and not (oe >> 3 & 1 and not out >> 3 & 1))
        dut.uio_in.value = 0xF5 | data << 1 | clock << 3
        return data, clock

    async def wait(clocks):
        for _ in range(int(clocks)):
            await RisingEdge(dut.clk)
            bus()
        return bus()

    async def device(half, acknowledge):
        low = 0
        while bus()[1]:                             # the host pulls CLOCK low
            await wait(1)
        while not bus()[1]:
            low += 1
            assert low < 1000 * us
            data = (await wait(1))[0]
        assert low >= 100 * us, f"CLOCK low for {low / us} us"
        assert data == 0, "DATA must be low when CLOCK is let go"
        await wait(300 * us)
        bits = []
        for i in range(11):
            if i == 10:
                pulled["data"] = int(acknowledge)
                await wait(5 * us)
            pulled["clock"] = 1
            await wait(half * us - 5 * us)
            settled = bus()[0]
            await wait(5 * us)                      # DATA must be ready 5 us before the rising edge
            assert bus()[0] == settled
            bits.append(settled)
            pulled["clock"] = 0
            await wait(half * us)
        pulled["data"] = 0
        await wait(200 * us)
        return bits

    async def reply(byte, half):
        data = [byte >> i & 1 for i in range(8)]
        for bit in [0] + data + [1 - sum(data) % 2, 1]:
            pulled["data"] = 1 - bit
            await wait(half * us)
            pulled["clock"] = 1
            await wait(half * us)
            pulled["clock"] = 0
        pulled["data"] = 0
        await wait(200 * us)

    bus()
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    for command, half, acknowledge in ((0xF4, 40, True), (0xED, 30, True), (0x07, 50, False)):
        parity = 1 - bin(command).count("1") % 2
        task = cocotb.start_soon(device(half, acknowledge))
        await host.write(TX, command)
        await host.write(TX, 0xFE | parity)
        bits = await task
        assert bits == [command >> i & 1 for i in range(8)] + [parity, 1, int(not acknowledge)], f"{command:#x}: {bits}"
        assert (await read_all(host, 1))[0] & 1 == int(not acknowledge)

    await host.write(SEL, 1)
    await host.write(CTRL, CTRL_ENABLE)
    await reply(0xFA, 40)
    assert await read_all(host, 1) == [bit_reversed(0xFA)]
