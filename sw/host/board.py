"""Set up the chip on a Tiny Tapeout demo board (MicroPython, with Tiny Tapeout's `ttboard` SDK).

    chip = board.connect()

Written from the SDK's source (TinyTapeout/tt-micropython-firmware, December 2026). Not tried on a board.
The host SPI is ui_in[0] = SCK, ui_in[1] = CS_N, ui_in[2] = MOSI, uo_out[0] = MISO.
"""
import time

from machine import Pin, SoftSPI
from ttboard.demoboard import DemoBoard
from ttboard.mode import RPMode

import protoemu

PROJECT = "tt_um_protocol_emulator"


def connect(project=PROJECT, clock_hz=60000000, baudrate=1000000):
    """Select the design, start its clock, reset it and return a protoemu.Chip that has answered."""
    tt = DemoBoard.get()
    if not tt.shuttle.has(project):
        raise OSError("this board's chip has no design called " + project)
    if not tt.shuttle.get(project).enable():
        raise OSError("the board refused to enable " + project)

    tt.mode = RPMode.ASIC_RP_CONTROL          # the microcontroller drives ui_in (this rebuilds the pin objects)
    tt.uio_oe_pico.value = 0                  # leave uio (P11..P18) to the chip
    tt.pins.safe_bidir()
    for i in range(3, 8):                     # release P0..P4, so that your own signals can drive them
        getattr(tt.pins, "pin_ui_in%d" % i).init(Pin.IN)

    cs = tt.pins.pin_ui_in1
    cs.init(Pin.OUT, value=1)
    spi = SoftSPI(baudrate=baudrate, polarity=0, phase=0,
                  sck=tt.pins.pin_ui_in0, mosi=tt.pins.pin_ui_in2, miso=tt.pins.pin_uo_out0)

    start_pin = tt.pins.pin_ui_in7            # P4 high at the end of reset would start the protocol detector by itself
    start_pin.init(Pin.OUT, value=0)
    tt.clock_project_PWM(clock_hz)
    tt.reset_project(True)
    time.sleep_ms(10)
    tt.reset_project(False)
    time.sleep_ms(10)
    start_pin.init(Pin.IN)

    chip = protoemu.Chip(protoemu.SPITransport(spi, cs))
    chip.check_id()
    return chip
