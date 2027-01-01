<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

A reprogrammable protocol emulator. A protocol is not fixed in hardware: it is a state table that the host loads over
SPI, so the chip can run protocols it was not designed for.

There are two identical engines. Each one has:

- a state machine of up to 32 states, with timed states, conditional transitions and two 4-bit counters;
- 8-bit transmit and receive shift registers with queues to and from the host: 16 received bytes, and 2048 bytes to send
  in engine 0 (an SRAM block) or 8 in engine 1;
- optional line-coding blocks: bit stuffing, NRZI, a CRC of 1 to 16 bits, and receive resynchronisation;
- three output signals (`line`, `sck`, `cs_n`) and two inputs, each assigned to any protocol pin by a pin matrix,
  with open drain on the bidirectional pins.

The repository's `programs/` directory holds example state tables (UART, SPI, I2C, CAN and USB low-speed pieces), and
`sw/compiler/smc.py` compiles them. Properties of the hardware and of example programs are checked with formal proofs
(`formal/`).

With no host at all, a protocol detector can listen on `P11` and `P12`, recognise a UART, SPI, I2C or CAN signal
(or infer a simple one), load an engine to receive it and pass the bytes out as UART on `P5` (`P4` high at reset starts
it). It also names, without receiving them, PS/2, WS2812, USB low-speed, Manchester, NEC infrared and 1-Wire. It calls the protocol known (`P7`) only after checking frame after frame that the signal obeys its rules. It only listens unless the transmit-enable pin and three other safeguards hold; `P5` to `P8` are its report pins
and always drive, so do not wire them to the unknown device. See `docs/autodetect.md`.

## How to test

Run the chip at 60 MHz. The host talks to it over SPI mode 0, MSB first, one register per chip-select
(SCK at most a sixth of the chip clock):

- write: byte 1 = `1AAAAAAA` (address), byte 2 = data
- read: byte 1 = `0AAAAAAA` (address), byte 2 = dummy; the value comes back during byte 2

Register `0x00` reads `0x5E`. To run a program:

1. Select an engine with `SEL` (`0x02`) and keep it disabled (`CTRL`, `0x03`, bit 0 = 0).
2. For every state, write the state number to `0x06`, the table word's bytes to `0x07`-`0x0C` and `0x16`
   (lowest byte first), then write `0x0D` to commit.
3. Set the tick period (`0x04`, `0x05`) and the pin numbers (`0x0E`-`0x11`, `0x17`).
4. Enable the engine with `CTRL` bit 0 (bit 1 stuffing, bit 2 NRZI, bit 3 open drain, bit 4 resync).
5. Write bytes to send to `0x12`; read received bytes from `0x13`. `0x14` reports the FIFO state.

The full register map is at the top of `src/host_regs.v`. Simulation tests are in `test/` (`make`, cocotb and
Icarus Verilog).

## External hardware

An SPI host (the demo board's RP2350). UART, SPI and I2C targets connect directly, at 3.3 V logic levels, with a
pull-up on open-drain lines. CAN and USB need a suitable transceiver or line interface.
