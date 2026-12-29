# Design, verification and requirements

One document for what the chip does, how it is built, how it was checked and how it meets the
[competition](https://blog.janestreet.com/protocol-emulator-asic-competition/) requirements. Details are in the linked
pages. State of the hardware described: `main` at `324dae7`. **Not yet manufactured.**

Contents: [1 Summary](#1-summary) · [2 Architecture](#2-architecture) · [3 Programming it](#3-programming-it) ·
[4 Protocols](#4-protocols) · [5 Protocol detector](#5-protocol-detector) · [6 Verification](#6-verification) ·
[7 Physical results](#7-physical-results) · [8 Requirements](#8-requirements) · [9 Limits](#9-limits)

## 1. Summary

The chip has no UART, SPI or I2C block. A protocol is a **state table** of up to 32 states that a host writes over SPI
into one of **two identical engines**. Hardware helpers do the bit-level work that would cost too many states: shift
registers and FIFOs, bit stuffing, NRZI, CRC, resynchronisation, arbitration, open drain and pulse-width timing. A
**pin matrix** puts any engine signal on any suitable one of 19 pins.

A second block, the **protocol detector**, listens to two wires with no host, works out what it is hearing, loads a
receiver into an engine and repeats the received bytes as UART. It can drive the observed bus only when four hardware
safeguards all hold.

| | |
|---|---|
| Process | IHP 130 nm CMOS5L, Tiny Tapeout, 8x4 tiles |
| Clock | 60 MHz |
| Engines | 2, each with 32 states, 3 outputs, 2 inputs, 8-byte FIFOs each way |
| Protocol pins | 19 (5 inputs, 6 outputs, 8 bidirectional), plus host SPI and an interrupt |
| Example programs | 48 |
| Source | 20 Verilog files, about 2,350 lines |

## 2. Architecture

```mermaid
flowchart LR
    host([Host<br/>SPI]) --> spi[SPI slave] --> regs[Registers]

    subgraph engine["Engine (two of these)"]
        direction TB
        table[State table<br/>32 words] --> sm[State machine<br/>timers, counters,<br/>shift registers]
        tick[Tick generator] --> sm
        txf[Send FIFO<br/>8 bytes] --> sm
        sm --> rxf[Receive FIFO<br/>8 bytes]
        sm <--> blocks[Stream blocks<br/>stuffing, NRZI, CRC]
    end

    regs -- table, settings --> engine
    regs <-- bytes --> engine
    engine --> matrix[Pin matrix]
    matrix -- synchronized inputs --> engine
    matrix <--> pins([19 protocol pins])
    pins -- "P11, P12" --> det[Protocol detector]
    det -- "loads tables, moves bytes" --> regs
    det --> gate[Transmit gate] --> pins
```

| Block | Source | What it does |
|-------|--------|--------------|
| Top level | `project.v` | reset synchronizer, shares the register bus between host and detector, pad enables |
| Host link | `host_spi_slave.v`, `host_regs.v` | SPI mode 0 slave and the register map |
| Engine wrapper | `engine_block.v` | one engine with its table, tick, FIFOs and input synchronizers |
| State machine | `engine_slice.v` | runs the table: dwell, actions, two `on` arcs and an `else` per state |
| Table, tick, FIFOs | `table_mem.v`, `tick_gen.v`, `byte_fifo.v` | 32 words of 51 bits; 16-bit tick period; 8-byte queues |
| Send path | `tx_pipeline.v`, `nrzi_encoder.v` | CRC, stuffing and line coding of outgoing bits |
| Receive path | `rx_pipeline.v`, `nrzi_decoder.v`, `bit_destuffer.v` | line decoding, stuff-bit removal, CRC check |
| Shared helpers | `crc_serial.v`, `stuff_tracker.v`, `bit_stuffer.v` | CRC of 1 to 16 bits; run counting. `bit_stuffer.v` is used only by proofs |
| Pin matrix | `pin_matrix.v` | signal to pin routing and open drain |
| Detector | `autodetect.v`, `detect_measure.v`, `autodetect_rom.v` | controller, measurement, receiver programs in ROM |
| Transmit gate | `tx_gate.v` | the only path from detector mode to the observed bus |

Design choices and why:

* **A table rather than a CPU.** One state does its pin, data and counter actions on the same clock and branches on the
  same word, so timing is set by `dwell` and the tick period, not by instruction count.
* **Helpers in hardware** so that CAN and USB fit in 32 states: stuffing, NRZI and CRC cost no states.
* **One engine design, twice**, so two independent channels run at once, or one sends while the other receives.
* **Timing cuts for 60 MHz** keep behaviour: the detector compares against registered values, and the CRC width, CRC-good
  flag and "stuff bit due" are decided into flip-flops. Changed CRC or stuffing settings take effect one clock later.
* No SRAM macro: the tables and FIFOs are flip-flops.

## 3. Programming it

The instruction set is a state table. One state says how long to stay, what to do to the pins, one data action, a
counter action and where to go next. It compiles to one 51-bit word.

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

That is the whole UART 8N1 transmitter. Full language, conditions, word layout and timing rules: [isa.md](isa.md).

Toolchain, Python 3 only:

| Tool | File |
|------|------|
| Compiler (assembler) | `sw/compiler/smc.py` |
| Upload image builder and presets | `sw/compiler/smimage.py`, `presets.py` |
| MicroPython host library and board setup | `sw/host/protoemu.py`, `board.py` |
| Local web page: pick a program, get files and wiring | `sw/ui/app.py` |

Use and examples: [using.md](using.md). Register map: the top of [`src/host_regs.v`](../src/host_regs.v). The host's SPI
clock must be a sixth of the chip clock or slower. Tables are loaded again after every power-up or reselection.

## 4. Protocols

| Family | Programs | Speed in the presets |
|--------|----------|----------------------|
| UART | send, receive; MIDI, DMX512, LIN master | 115200 (MIDI 31250, DMX 250k) |
| SPI | master and peripheral, modes 0 to 3 | 1 MHz master, peripheral up to 3.75 MHz |
| I2C | master (write, read, repeated START, stretching), arbitration, write-only target | 100 kHz; master up to 390 kHz and target at 400 kHz within the fast-mode limits |
| CAN | send, receive 0 to 8 bytes, acknowledge, error frames | 500 kbit/s |
| USB low speed | host: whole SETUP, OUT and IN transactions with automatic ACK; separate token and packet programs | 1.5 Mbit/s |
| Ethernet | 10BASE-T transmit: link pulses and frames | 10 Mbit/s |
| Debug | JTAG, SWD host | host choice |
| Devices | PS/2, 1-Wire, DHT, NEC infrared, servo, 74HC595, 74HC165 | per device |
| Lights and audio | WS2812, SK6812, DALI, Manchester receive, I2S in and out | per standard |

Speeds are set by the tick period, so others are possible within the engine's limits. What each program does **not** do:
[programs.md](programs.md). Demos and safe wiring: [bringup.md](bringup.md).

## 5. Protocol detector

1. **Listen** on `P11` and `P12` through a glitch filter (4 clocks, then 64 after a failed attempt, alternating).
2. **Measure** with counters only: bit time, idle levels, which wire is a clock, frame length (7 to 12 bit times, and
   only after 12 good frames in a row).
3. **Match** 16 features against stored signatures: UART, SPI modes 0 to 3, I2C, CAN (NEC and 1-Wire are named only).
4. Otherwise **infer** a generic clocked or asynchronous receiver from what was measured, and flag it as inferred.
5. Otherwise say **unknown** and listen again.
6. **Load** the receiver from ROM into engine 0 and repeat the bytes on `P5` at 115200.

The host, if any, is told: loaded, known or inferred, the features, the bit time and the frame length.

**Sending is off unless all four hold:** a stored signature matched (never an inferred one); the same result over 31
frames in a row; the transmit-enable pin is high and was seen low since reset; and the pad only ever pulls low. Only
UART, I2C and CAN can qualify.

Accuracy on **synthetic waveforms in the Python model** (12,000 cases): 83.4 % right, 16.3 % unknown, 0.17 % wrong guess
flagged as such, 0.10 % wrong but reported as known. Without heavy jitter, long spikes or short captures (6,000 cases),
97.2 % right. It has not been tried on a real wire. Design, rules and limits: [autodetect.md](autodetect.md).

## 6. Verification

Five layers. Full claim tables, assumptions and gaps: [verification.md](verification.md).

| Layer | What | Result on this hardware |
|-------|------|-------------------------|
| Formal proof (SymbiYosys, k-induction) | 36 proof sets in `formal/` | all pass |
| Non-vacuity | `formal/vacuity.sh`: each program suite must fail for a program that does nothing | 33 of 33 |
| Random whole-chip simulation | every output pin on every clock against a cycle-accurate Python model, random tables and host traffic | 95 of 95 sessions, 6.7 million clocks, 266 of 266 coverage bins |
| Mutation testing | `test/mutate_random.py` plants bugs in the RTL; the random test must notice each | 16 of 16 caught |
| Directed simulation (cocotb) and host tests | protocols against models of the other side; software against a fake chip | 56 protocol tests and 2 detector tests; pass |
| Gate level | the layout netlist under the cocotb tests (detector tests skipped) | pass |

The main formal results:

* **The engine equals a second, simpler description of it for any program table**, including tables nobody has written.
* The receive path delivers what a reference receiver written from the protocol rules does, for any table (4 states).
* The host side (SPI slave, registers, FIFOs, pin matrix) is proved block by block.
* **34 of the 48 programs** have proofs about their wire behaviour (two through an identical table), one more has a
  bounded check, 13 have neither.
* **The transmit gate is proved**: the chip cannot drive the observed bus without every safeguard. The detector's
  controller and parts of its measurement are proved; that it *recognizes* correctly is tested only.

Code coverage, measured with Verilator in CI on this hardware: **97.6 % of lines, 97.9 % of branches, 92.9 % of signal
toggles**. Most of what is missing is in the detector (rare rates and constant bits).

What this does not show: the models, monitors and RTL were written in the same project, largely by AI agents, so their
agreement is not independent confirmation. Nothing has run on an FPGA board or silicon, or against a real device.

## 7. Physical results

| Measure | Result |
|---------|--------|
| Tiny Tapeout flow | passes, with precheck and gate-level test (pull request 3, commit `479c304`) |
| Timing | 60 MHz (16.6 ns) met at the slow corner with 1.27 ns to spare, which is about 65 MHz |
| Area | 49 % of the 8x4 core, 39,899 cells without fill, 4,777 of them flip-flops |

The slowest path is inside engine 1, from the saved branch condition of the current state.

## 8. Requirements

| Requirement | How it is met | State |
|-------------|---------------|-------|
| Reprogrammable general protocol emulator, not fixed UART/SPI/I2C blocks | state tables loaded at run time; no protocol block | met |
| New protocols after fabrication | write a new table; engine proved for any table | met, within the [limits](#9-limits) |
| Start with UART, SPI and I2C | programs, tests and proofs for each | met |
| IHP CMOS5L, Tiny Tapeout template, 8x4 tiles | `info.yaml`, `gds.yaml` (`ihp-sg13cmos5l`) | met |
| Fits, and passes GDS and precheck | section 7 | met |
| Gate-level simulation (recommended) | CI `gl_test` | met |
| `rst_n` brings a known state | reset through two flip-flops; pads released while reset is held | met |
| Documented way of loading programs | SPI register map, host library | met |
| 24 pins | 8 in, 8 out, 8 both, as in `info.yaml` | met |
| Clock the demo board can give | 60 MHz | met |
| Open source, public repository | Apache 2.0 | met |
| RTL, tests | `src/`, `test/`, `formal/`, `sw/tests/` | met |
| Documentation of architecture and instruction set | this page, [isa.md](isa.md) | met |
| Assembler or toolchain with example programs | section 3, 48 programs | met |
| Write-up of the verification approach | section 6, [verification.md](verification.md) | met |
| Description of AI tool use | to be written by the team | **open** |
| Submit by 18 January 2027, 23:59 AoE | the form link is emailed to people signed up on the competition page | **open** |

Suggested and stretch goals:

| Goal | State |
|------|-------|
| Low-speed USB | host side: complete transactions, tested against a model device. No device side |
| 10 Mbit Ethernet | transmit: link pulses and frames, bit-exact. Up to 8 free data bytes a frame, the rest is filler. No receive |
| JTAG, SWD, PS/2, CAN | programs for all four, with the limits in [programs.md](programs.md) |
| SPI modes 0 to 3 | all four, both roles, each proved |
| I2C 100 and 400 kHz | both; the master's SCL is 99 or 390 kHz |
| Protocols at the same time; controller and target roles | two engines; SPI and I2C have both roles, I2C target writes only |
| A unique capability | the on-chip protocol detector with its proved transmit gate |
| Video or demo (optional) | not done |

Judging weighs flexibility first, then the protocols shown, unique capability, and design and verification quality.
The strongest evidence for flexibility here is the any-table engine proof and the range of protocols on one set of
hardware. **Not shown:** a protocol chosen after the hardware was frozen.

## 9. Limits

* 32 states a table (`i2c_master` uses all of them; a whole SWD transfer would need about 49).
* Three outputs and two inputs per engine; two engines; no complemented output for a differential pair.
* 8-byte FIFOs, which the host must keep up with.
* A bit needs several 60 MHz clocks: 10 Mbit/s Ethernet, at 6 clocks a bit, is the limit.
* The host link carries at most about 5 Mbit/s of data. USB packets over 8 bytes and Ethernet frames need a host that
  writes at 5 and 10 MHz SCK without pauses; the MicroPython library is slower than that.
* The detector does not load 1 Mbit/s receivers, does not receive frames of 11 bit times or more, and cannot know bit
  order, inversion or meaning from listening.
* CAN and USB need a transceiver or other outside circuit.
* The detector's report pins `P5` to `P8` always drive while it is on: do not wire them to the unknown device.
