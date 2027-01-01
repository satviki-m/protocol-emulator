# Protocol Emulator ASIC

A chip that is told its protocol after it is made. Entry for the
[Jane Street protocol-emulator ASIC competition](https://blog.janestreet.com/protocol-emulator-asic-competition/)
(Tiny Tapeout, IHP 130 nm CMOS5L, 8x4 tiles). **Not yet manufactured.** The design
passes layout, precheck and the gate-level test and meets 60 MHz at the slow corner ([status](#status)).

## What it is

A protocol is a finite flowchart plus some bit-level plumbing. So the chip has no UART or CAN block. It has:

* **two engines**, each running a **state table** of up to 32 states that a host loads over SPI;
* **plumbing in hardware** that a table can use: shift registers and byte queues (2048 bytes to send in
  engine 0, in an SRAM block), bit stuffing, NRZI, a CRC of 1 to 16 bits,
  receive resynchronisation, bus arbitration, open drain and a pulse-width timer;
* a **pin matrix**: any engine signal on any suitable one of 19 pins;
* a **protocol detector** that can listen to a wire with no host, work out what it is and set an engine up to receive it.
  It knows 13 protocols by name: UART, MIDI, LIN, DMX512, SPI, I2C and CAN, which it also receives (the host software tells MIDI, LIN and DMX512 from other UARTs), and PS/2, WS2812, USB
  low-speed, Manchester, NEC infrared and 1-Wire, which it only names.

A new protocol is a new table, not new Verilog.

```mermaid
flowchart LR
    host([Host, SPI]) --> regs[Registers]
    regs -- tables, settings, bytes --> eng[Two engines<br/>state table + stream blocks]
    eng <--> matrix[Pin matrix] <--> pins([19 protocol pins])
    pins -- P11, P12 --> det[Protocol detector]
    det -- loads a table, moves bytes --> regs
    det --> gate[Transmit gate] --> pins
```

## What a protocol looks like

The whole serial (UART 8N1) transmitter, [`programs/uart_tx.sm`](programs/uart_tx.sm). One bit is 8 ticks; the tick
period sets the baud rate.

```
state IDLE  { dwell 0; pins line=1;
              on tx_nonempty -> START;  else -> IDLE }
state START { dwell 7; pins line=0; pull; c0 = 8;
              else -> DATA }
state DATA  { dwell 7; shift_out; c0--;
              on c0_zero -> STOP;  else -> DATA }
state STOP  { dwell 7; pins line=1;
              else -> IDLE }
```

Each state says what to do on entry, how long to stay and where to go next. It compiles to one 51-bit word.
The full language, the word layout and the timing rules are in [docs/isa.md](docs/isa.md).

## Protocols

56 programs are in [`programs/`](programs/). Many cover only part of their protocol: [docs/programs.md](docs/programs.md)
says what each does not do.

| Family | Programs |
|--------|----------|
| Serial | UART (also with parity or two stop bits), MIDI, DMX512, LIN master |
| Buses | SPI modes 0 to 3 (both ends; master messages of any length), I2C master and target, 1-Wire master, CAN, USB low-speed host |
| Debug and input | JTAG, SWD host, PS/2 in both directions |
| Pulses and light | WS2812, SK6812, servo in and out, NEC infrared, DHT sensors, DALI, Manchester receive |
| Audio and expansion | I2S in and out, 74HC595 and 74HC165 shift registers |
| Network | 10BASE-T Ethernet, transmit only, whole frames up to 1518 bytes |

Required by the competition: UART, SPI and I2C. Not covered: an I2C target that can
be read (writes only so far), a USB device, receiving Ethernet.

## Three demos

For a Tiny Tapeout demo board; steps and safe wiring in [docs/bringup.md](docs/bringup.md). **None has run on a board.**

| Demo | What it shows | Run so far |
|------|---------------|------------|
| [First demo, no wires](docs/bringup.md#3-first-demo-no-wires-at-all) | one engine sends serial data, the other receives it inside the chip | on the software chip model |
| [CAN on one wire](docs/bringup.md#46-can-on-one-wire) | two engines talk CAN, with stuffing, CRC and acknowledge in hardware and tables | on the software chip model |
| [Find out an unknown signal](docs/bringup.md#47-find-out-an-unknown-signal-the-detector) | the chip identifies a signal with no host and repeats its bytes | this script nowhere; detection itself in chip simulation (`test/test_detect.py`) |

## What is proved

"Proved" means by induction on the RTL: at every clock, for all inputs the stated assumptions allow.
Details, assumptions and gaps: [docs/verification.md](docs/verification.md).

| Claim | Scope |
|-------|-------|
| The engine does what a second, simpler description of it does | **any program table**, including ones nobody has written |
| The receive path delivers what a reference receiver does | any program table, 4-state engine |
| The host side works: SPI slave, registers, byte FIFOs, pin matrix | block by block |
| Programs behave as their protocol requires on the wire, in the parts stated | **42 of the 56** (two because their tables are identical to the UART ones); one more has a bounded check; 13 have neither |
| The detector cannot drive the observed bus unless every safeguard holds | the transmit gate |
| The detector calls a protocol **known only while its frames obey the rules** | any signal, noise included; UART, SPI, I2C, CAN |
| **A clean UART signal is always recognised and becomes known** | 8N1, 1200 to 115200 baud, sender within 1.2 %; [exact terms](docs/autodetect.md#4a-what-known-means-and-what-is-proved-about-it). Not proved for the other protocols |
| The detector's controller behaves, and its measurements stay in range | for anything the measurement reports |

The golden models and monitors were written inside the project, mostly by AI agents, so agreement with them is not
independent confirmation.

## How far the flexibility claim is shown

* Shown: one set of hardware runs the families above; the engine proof covers any table.
* **Not shown: a protocol chosen after the hardware was frozen.** The hardware was still changing while programs were
  written; the pulse-width timer, for one, was added so that pulse protocols could be received.
* Limits a new protocol can hit: 32 states (`i2c_master` uses all of them; a whole SWD transfer would need about 49);
  three outputs and two inputs per engine; two engines; no complemented output for a differential pair; 16-byte receive queues, and an 8-byte
  send queue in engine 1, that the host must keep up with; a bit needs several 60 MHz clocks, and 10 Mbit/s Ethernet, at 6 clocks a bit, is the limit.

## Status

| Measure | Result | Read it as |
|---------|--------|------------|
| Random whole-chip test against a Python model | 113 of 113 sessions agree, 276 of 276 coverage bins | simulation; the model was written from the RTL, detector included |
| Detector, 18,000 synthetic cases | 76.9 % right, 22.0 % "unknown", 1.07 % wrong guess (flagged), **none wrong and called known** | the Python model on simulated waveforms |
| the same, without heavy jitter, long spikes or short captures (9,000) | 98.6 % right | the same |
| Detector, 9,800 harder cases | 74.4 % right, 24.7 % "unknown", 0.94 % wrong guess, **none wrong and called known** | the same |
| Size | 66 % of the 8x4 core | layout of commit `d6d9ef3`, which has everything but the recognition of the last seven protocols. That adds 10 % to the cells before layout; **not laid out yet** |
| Timing | 60 MHz met with 0.45 ns to spare at the slow corner (61.9 MHz) | the same. The slowest paths have been shortened since, by about 23 % in an estimate before layout |

Nothing has run on an FPGA board or silicon, or against a real device.

## Try it

Without a board, with Python 3:

```sh
python -m unittest discover -s sw/tests     # host software and detector model
python sw/model/stress.py                   # the detector numbers above (uses every CPU core)
python sw/ui/app.py                         # local web page: choose a program, get the board files and the wiring
```

With Icarus Verilog: `python test/run_random.py`, or `cd test && make` (cocotb, after
`pip install -r test/requirements.txt`). Proofs need SymbiYosys: `sh formal/engine/run.sh sby`, and likewise for the
other folders in [`formal/`](formal/). To use a chip on a board: [docs/using.md](docs/using.md).

## Documents

| Document | Contents |
|----------|----------|
| [docs/design.md](docs/design.md) | the whole design, how it was verified, how it meets the requirements |
| [docs/overview.md](docs/overview.md) | one page, with a fuller block diagram |
| [docs/isa.md](docs/isa.md) | the program language, the table word, timing, pins |
| [docs/programs.md](docs/programs.md) | what each program supports and does not |
| [docs/verification.md](docs/verification.md) | what is proved, bounded, tested, unchecked |
| [docs/autodetect.md](docs/autodetect.md) | the protocol detector: design, rules, measurements |
| [docs/using.md](docs/using.md), [docs/bringup.md](docs/bringup.md) | host software; demos and safe wiring |
| [docs/info.md](docs/info.md) | the Tiny Tapeout datasheet page |
| [docs/history.md](docs/history.md) | the design document as first planned |

Licence: [Apache 2.0](LICENSE).
