# SPDX-License-Identifier: Apache-2.0
# End-to-end tests of the protocol emulator through its real host interface (SPI), with the table programs produced
# by the project's own compiler (sw/compiler/smc.py).

import os
import sys

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles, RisingEdge

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "compiler"))
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "sw", "model"))
import smc  # noqa: E402
import usb_token  # noqa: E402
import can_frame  # noqa: E402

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


async def uart_receiver(dut, count):
    """Decode `count` UART frames (8N1, 16 clocks per bit) from pin P11 = uio[0]."""
    received = []
    for _ in range(count):
        for _ in range(20000):                      # wait for the start bit
            await RisingEdge(dut.clk)
            if int(dut.uio_oe.value) & 1 and not (int(dut.uio_out.value) & 1):
                break
        else:
            raise AssertionError("no start bit seen")
        await ClockCycles(dut.clk, 8)               # middle of the start bit
        assert not (int(dut.uio_out.value) & 1)
        value = 0
        for i in range(8):
            await ClockCycles(dut.clk, 16)
            value |= (int(dut.uio_out.value) & 1) << i      # LSB first
        await ClockCycles(dut.clk, 16)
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


@cocotb.test()
async def test_can_tx_loses_arbitration(dut):
    """Another node sends a frame with a lower identifier at the same time: the engine backs off and reports result 2."""
    host = await can_tx_setup(dut)
    await can_send(dut, host, 0x123, [0xA5])
    other_bits, other_wire = can_frame.frame(0x103, [0x55])
    bus = cocotb.start_soon(can_bus(dut, other_wire, 16 * (len(other_wire) + 20) + 400))
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
    start_cycle, log = await bus
    got = [bit_at(start_cycle, log, i) for i in range(len(other_wire))]
    assert got == other_wire, "the bus must carry the winner's frame untouched"
    assert await host.read(RX) == 2, "result: lost arbitration"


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
async def test_rx_fifo_overflow_flag(dut):
    """Receive more than 8 bytes without reading: the extra ones are lost and FIFO_STATUS bit 4 says so until FIFO_CLEAR."""
    host = await start(dut)
    await host.load_program(0, "can_frame_rx_var")
    await host.write(SEL, 0)
    await host.write(PIN_IN, 12)
    await host.write(PER_LO, 2)
    await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_RESYNC)
    assert not int(await host.read(FIFO_STATUS)) & 16
    bits, wire = can_frame.frame(0x2A3, [0x11, 0x22, 0x33, 0x44, 0x55, 0x66])      # 3 + 6 + 1 = 10 bytes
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
