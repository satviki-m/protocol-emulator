# SPDX-License-Identifier: Apache-2.0
# Cross-checks with an outside reference: the chip's wire signals (and the CAN model frames the proofs and tests rely
# on) are decoded by sigrok's protocol decoders, which were written independently of this project, and the decoded
# bytes must be the ones sent. The traces and decoder output are kept in test/sigrok_traces/.
# The tests are skipped when sigrok-cli is not installed (CI installs it and sets SIGROK_REQUIRED=1).

import re

import cocotb
from cocotb.triggers import ClockCycles

import sigrok_check as sr
from test import (CTRL, CTRL_ENABLE, CTRL_OPEN_DRAIN, CTRL_STUFF, I2CDevice, PER_LO,
                  PIN_CS, PIN_IN, PIN_IN2, PIN_LINE, PIN_SCK, SEL, TX, can_bus, can_tx_setup, read_all, receive,
                  send_all, spi_device, start)
from test import can_frame  # noqa: E402  (the model, on the path test.py sets up)

BAUD_16 = sr.SAMPLE_RATE // 16                      # a bit of 16 clocks (a tick every 2 clocks, 8 ticks a bit)


@cocotb.test(skip=sr.skip)
async def test_sigrok_uart_tx(dut):
    """uart_tx on P11: sigrok's UART decoder (8N1, LSB first) reads the bytes that were sent."""
    sent = [0x55, 0xA3, 0x00, 0xFF, 0x3C, 0x81]
    host = await start(dut)
    await host.load_program(0, "uart_tx")
    await host.write(SEL, 0)
    await host.write(PIN_LINE, 11)
    await host.write(PER_LO, 2)
    for byte in sent:
        await host.write(TX, byte)
    rec = sr.Recorder(dut, {"tx": (0, "out")})
    cocotb.start_soon(rec.run())
    await host.write(CTRL, CTRL_ENABLE)
    await ClockCycles(dut.clk, 16 * 10 * len(sent) + 200)
    texts = sr.decode("uart_tx", rec.stop(), f"uart:tx=tx:baudrate={BAUD_16}:format=hex", "uart=tx-data:tx-warnings")
    assert sr.hex_bytes(texts) == sent, texts
    assert not [t for t in texts if not re.fullmatch(r"[0-9A-Fa-f]{2}", t)], f"decoder warnings: {texts}"


@cocotb.test(skip=sr.skip)
async def test_sigrok_spi_master_modes(dut):
    """The SPI master in modes 0 to 3: sigrok's SPI decoder, set to the same CPOL and CPHA, reads MOSI and MISO."""
    host = await start(dut)
    for mode in range(4):
        await host.write(SEL, 0)
        await host.write(CTRL, 0)
        await host.load_program(0, f"spi_master_mode{mode}")
        for reg, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_CS, 13), (PIN_IN, 14), (PER_LO, 2)):
            await host.write(reg, pin)
        rec = sr.Recorder(dut, {"mosi": (0, "out"), "sck": (1, "out"), "cs": (2, "out"), "miso": (3, "in")})
        cocotb.start_soon(rec.run())
        await host.write(CTRL, CTRL_ENABLE)
        pairs = ((0xA5, 0x3C), (0x01, 0x81), (0x7E, 0xE7))
        for sent, reply in pairs:
            device = cocotb.start_soon(spi_device(dut, mode, reply))
            await host.write(TX, sent)
            assert await device == sent, f"mode {mode}"
            assert await read_all(host, 1) == [reply], f"mode {mode}"
        await ClockCycles(dut.clk, 20)
        samples = rec.stop()
        pd = (f"spi:clk=sck:mosi=mosi:miso=miso:cs=cs:cpol={mode >> 1}:cpha={mode & 1}:bitorder=msb-first:wordsize=8"
              ":cs_polarity=active-low")
        mosi = sr.decode(f"spi_mode{mode}_mosi", samples, pd, "spi=mosi-data")
        miso = sr.decode(f"spi_mode{mode}_miso", samples, pd, "spi=miso-data")
        assert sr.hex_bytes(mosi) == [p[0] for p in pairs], f"mode {mode} MOSI: {mosi}"
        assert sr.hex_bytes(miso) == [p[1] for p in pairs], f"mode {mode} MISO: {miso}"


def i2c_events(texts):
    """sigrok's I2C annotations as short tokens: S, Sr, P, A, N, W48 (address write), R48, D:DE (data either way)."""
    out = []
    for t in texts:
        m = re.fullmatch(r"(Address|Data) (read|write): ([0-9A-Fa-f]{2})", t)
        if m:
            kind = {"Address": "W" if m.group(2) == "write" else "R", "Data": "D:"}[m.group(1)]
            out.append(kind + m.group(3).upper())
        elif t in ("Read", "Write"):                  # the R/W bit, already in the address annotation
            continue
        elif t in ("Start", "Start repeat", "Stop", "ACK", "NACK"):
            out.append({"Start": "S", "Start repeat": "Sr", "Stop": "P", "ACK": "A", "NACK": "N"}[t])
        else:
            out.append("?" + t)
    return out


@cocotb.test(skip=sr.skip)
async def test_sigrok_i2c_master(dut):
    """i2c_master writes two registers of a model device and reads them back with a repeated START, then addresses
    nobody: sigrok's I2C decoder sees the same START/STOP, addresses, data and ACK bits on the bus."""
    host = await start(dut)
    await host.load_program(0, "i2c_master")
    await host.write(SEL, 0)
    for reg, pin in ((PIN_LINE, 11), (PIN_SCK, 12), (PIN_IN, 11), (PIN_IN2, 12), (PER_LO, 2)):
        await host.write(reg, pin)
    device = I2CDevice(dut, 0x48)
    cocotb.start_soon(device.run())
    rec = sr.Recorder(dut, {"sda": (0, "in"), "scl": (1, "in")})          # the bus as the device model resolves it
    cocotb.start_soon(rec.run())
    await host.write(CTRL, CTRL_ENABLE | CTRL_OPEN_DRAIN)
    await send_all(dut, host, [1, 2, 0x90, 2, 0x10, 2, 0xDE, 2, 0xAD, 0])
    await receive(dut, host, 4)
    await send_all(dut, host, [1, 2, 0x90, 2, 0x10, 1, 2, 0x91, 3, 4, 0])
    assert (await receive(dut, host, 5))[3:] == [0xDE, 0xAD]
    await send_all(dut, host, [1, 2, 0x22, 0])
    await receive(dut, host, 1)
    await ClockCycles(dut.clk, 200)
    texts = sr.decode("i2c_master", rec.stop(), "i2c:scl=scl:sda=sda",
                      "i2c=start:repeat-start:stop:ack:nack:address-read:address-write:data-read:data-write")
    want = ["S", "W48", "A", "D:10", "A", "D:DE", "A", "D:AD", "A", "P",
            "S", "W48", "A", "D:10", "A", "Sr", "R48", "A", "D:DE", "A", "D:AD", "N", "P",
            "S", "W11", "N", "P"]
    assert i2c_events(texts) == want, f"decoded {i2c_events(texts)}\nwanted  {want}"


def can_fields(texts):
    """The identifier, data length, data bytes, CRC value and ACK slot ("ACK" or "NACK") of each frame sigrok's CAN
    decoder found, and any text that looks like an error or warning."""
    frames, problems = [], []
    for t in texts:
        m = re.search(r"Identifier: (\d+)", t)
        if m:
            frames.append({"id": int(m.group(1)), "dlc": None, "data": [], "crc": None, "ack": None})
            continue
        if not frames:
            continue
        m = re.search(r"Data length code: (\d+)", t)
        if m:
            frames[-1]["dlc"] = int(m.group(1))
        m = re.search(r"Data byte \d+: 0x([0-9a-fA-F]+)", t)
        if m:
            frames[-1]["data"].append(int(m.group(1), 16))
        m = re.search(r"CRC-15 sequence: 0x([0-9a-fA-F]+)", t)
        if m:
            frames[-1]["crc"] = int(m.group(1), 16)
        m = re.search(r"ACK slot: (\w+)", t)
        if m:
            frames[-1]["ack"] = m.group(1)
        if re.search(r"error|must be|invalid|warning", t, re.IGNORECASE):
            problems.append(t)
    return frames, problems


CAN_ANNOTATIONS = "can"                             # every annotation class of the decoder


@cocotb.test(skip=sr.skip)
async def test_sigrok_can_model(dut):
    """The reference model's CAN frames (sw/model/can_frame.py), which the proofs and tests use as the truth, are what
    sigrok's CAN decoder expects: right identifier, length, data and CRC value, stuffed correctly. No chip involved."""
    del dut
    cases = [(0x123, [0xA5]), (0x000, []), (0x7FF, [0xFF] * 8), (0x2A3, [0x11, 0x00, 0xFF]), (0x114, []),
             (0x555, [0x00] * 8), (0x0F0, [0x1F, 0xE0, 0x07])]
    levels = [1] * 160
    for ident, data in cases:
        _, wire = can_frame.frame(ident, data)
        levels += wire + [1, 0] + [1] * 8 + [1] * 3           # CRC delimiter, ACK slot (pulled), ACK delimiter, EOF, IFS
    samples = {"can": [b for b in levels for _ in range(16)]}
    texts = sr.decode("can_model", samples, f"can:can_rx=can:nominal_bitrate={BAUD_16}", CAN_ANNOTATIONS)
    frames, problems = can_fields(texts)
    assert not problems, f"decoder complaints: {problems}"
    assert [(f["id"], f["dlc"], f["data"], f["crc"], f["ack"]) for f in frames] == \
        [(i, len(d), d, can_frame.crc15(can_frame.frame(i, d)[0][:-15]), "ACK") for i, d in cases], f"decoded {frames}"


@cocotb.test(skip=sr.skip)
async def test_sigrok_can_tx(dut):
    """can_frame_tx sends frames with 1, 0 and 3 data bytes, a model node pulls the ACK slot: sigrok's CAN decoder reads
    the same identifiers, data and CRC values from the bus, acknowledged, with no stuffing or form complaint."""
    host = await can_tx_setup(dut)
    cases = [(0x123, [0xA5]), (0x155, []), (0x2A3, [0x11, 0x00, 0xFF])]
    bus = []
    for ident, data in cases:
        await host.write(SEL, 0)
        await host.write(CTRL, 0)
        bits, wire = can_frame.frame(ident, data)
        body = bits[:19 + 8 * len(data)]
        for byte in [len(data)] + can_frame.pack_bytes(body + [0] * (-len(body) % 8)):
            await host.write(TX, byte)
        n = len(wire)
        watcher = cocotb.start_soon(can_bus(dut, [1] * (n + 1) + [0], 16 * (n + 20) + 400))
        await host.write(CTRL, CTRL_ENABLE | CTRL_STUFF | CTRL_OPEN_DRAIN)
        _, log = await watcher
        bus += log
    texts = sr.decode("can_tx", {"can": bus}, f"can:can_rx=can:nominal_bitrate={BAUD_16}", CAN_ANNOTATIONS)
    frames, problems = can_fields(texts)
    assert not problems, f"decoder complaints: {problems}"
    assert [(f["id"], f["dlc"], f["data"], f["crc"], f["ack"]) for f in frames] == \
        [(i, len(d), d, can_frame.crc15(can_frame.frame(i, d)[0][:-15]), "ACK") for i, d in cases], f"decoded {frames}"
