# Protocol Emulator ASIC

A chip that is told its protocol after it is made. Entry for the
[Jane Street protocol-emulator ASIC competition](https://blog.janestreet.com/protocol-emulator-asic-competition/)
(Tiny Tapeout, IHP 130 nm CMOS5L, 8x4 tiles, deadline **2027-01-18 23:59 AoE**). **Not yet manufactured.**

## What it is

A protocol is a finite flowchart plus some bit-level plumbing. So the chip has no UART or CAN block: it has **two small
engines that each run a state table** of up to 32 states, loaded by a host over SPI, next to hardware for the plumbing
(bit stuffing, NRZI, CRC, receive resynchronisation, arbitration, a pulse-width timer). A new protocol is a new table,
not new Verilog. A second block, the **protocol detector**, can listen to a wire with no host, work out what it is
(UART, SPI, I2C, CAN, or a simple made-up one) and set an engine up to receive it.

[Block diagram and one-page overview](docs/overview.md). 38 example programs are in [`programs/`](programs/): UART, SPI,
I2C, CAN, USB low-speed, 1-Wire, PS/2, JTAG, SWD, MIDI, DMX512, DALI, LIN, NEC infrared, WS2812, I2S, shift registers,
servo, DHT sensors and more. Many cover only part of their protocol ([section 10](#10-protocol-coverage-matrix-and-concurrency)).

## What is proved

"Proved" means by induction on the RTL: at every clock, for all inputs the stated assumptions allow.
Assumptions, bounded and tested items and gaps: [docs/verification.md](docs/verification.md).

| Claim | Scope |
|-------|-------|
| The engine does what a second, simpler description of it does | **any program table**, including ones nobody has written |
| The receive path delivers what a reference receiver does | any program table, 4-state engine |
| The host side works: SPI slave, registers, byte FIFOs, pin matrix | block by block |
| Programs behave as their protocol requires on the wire, in the parts stated | **22 of the 38**, two of them because their tables are identical to the UART ones; one more has a bounded check; 15 have neither |
| The detector cannot drive the observed bus unless every safeguard holds | the transmit gate only, not the rest of the detector |

The golden models and monitors were written in this project, most of it by AI agents, so agreement with them is not
independent confirmation ([how AI was used](docs/ai-usage.md)).

## Results

| Measure | Result | Read it as |
|---------|--------|------------|
| Detector, 10,800 synthetic cases | 74.8 % right, 24.4 % "unknown", 0.7 % wrong guess (flagged as a guess), 0.09 % wrong but "known" | the Python model on simulated waveforms |
| Detector, 11,800 harder cases | 77.3 % right, 21.1 % unknown, 1.5 % guess, 0.13 % wrong-known | the same |
| Random whole-chip test against a Python model | 73 of 74 sessions with the detector's start pin held low; 40 of 74 as shipped | the model does not include the detector |
| Size | about 57 % of the 8x4 core | **estimate** from 21,126 generic Yosys cells |
| Last layout with a timing result (commit `ef7188e`) | DRC, LVS, antenna clean, about 39 % full; **60 MHz missed by 2.6 ns** at the slow corner | older and smaller design |
| Later layout (commit `b4e4820`) | built; precheck and gate-level test passed | as reported from CI; timing not read |

## Try it

Without a board, with Python 3:

```sh
python -m unittest discover -s sw/tests     # host software and detector model
python sw/model/stress.py                   # the detector numbers above (uses every CPU core)
python sw/ui/app.py                         # local web page: choose a program, get the board files and the wiring
```

With Icarus Verilog: `cd test && make` (cocotb, after `pip install -r test/requirements.txt`). Proofs need SymbiYosys:
`sh formal/engine/run.sh sby`, and likewise for the other folders in [`formal/`](formal/). On a Tiny Tapeout demo board
(once the chip exists): [Using the chip](#using-the-chip-from-a-host) and [bring-up and demos](docs/bringup.md).

## What is not done

* **The present design has not been through the layout flow**, so neither its area nor its timing is known.
* Nothing has run on an FPGA board or silicon, or against a real device. Protocol peers are models.
* The protocol detector is proved only at its transmit gate; two chip-level tests cover a UART and a made-up protocol.
* 15 programs have no proof.
* The random whole-chip test does not pass as shipped: its model lacks the detector, which the random pins start
  ([verification.md](docs/verification.md), section 4).

## Documents

| Document | Contents |
|----------|----------|
| [docs/overview.md](docs/overview.md) | one page with the block diagram |
| [docs/verification.md](docs/verification.md) | what is proved, bounded, tested, unchecked |
| [docs/autodetect.md](docs/autodetect.md) | the protocol detector: design, rules, measurements |
| [docs/bringup.md](docs/bringup.md) | demos on the board, and safe wiring |
| [docs/info.md](docs/info.md) | the Tiny Tapeout datasheet page |
| [docs/ai-usage.md](docs/ai-usage.md) | how AI was used |
| the rest of this page | how to use the chip, then the design document |

The design document (sections 1 to 18 below) was written as the plan, before the code. Where the chip differs, an
**As built** note says so; *(est.)* marks an estimate and *(open)* a decision open when written.

---

## Using the chip from a host

You need Python 3 and a copy of this repository; nothing to install to make the files. To *run* them you also need a
Tiny Tapeout demo board with MicroPython and this design on its chip, which does not exist until the chip is made.

```
git clone <this repository's URL>
cd <the folder it made>
python sw/ui/app.py
```

(On macOS and Linux, type `python3` where this page says `python`.) The last command opens a page on your own computer;
stop it with Ctrl+C.

1. **Choose what the chip should do**, from the list below or with your own `.sm` program.
2. **Choose pins and a speed.** Everything else each shipped program needs is already set.
3. **Make the files.** The page writes `sw/ui/out/<program>/` and shows the wiring. With a board plugged in by USB and
   `python -m pip install mpremote` done once, **Run on the board** copies the folder to the board and runs its
   `main.py`. Edit `main.py` to change what is sent; making the files again overwrites it.

| Program | What it does |
|---------|--------------|
| `uart_tx`, `uart_rx` | Send, or receive, serial data (8N1) |
| `spi_master_mode0` | SPI master: send a byte and read the answer |
| `spi_peripheral_mode0` | SPI peripheral, without chip select |
| `i2c_master_write1`, `i2c_master_arb` | I2C master writing one byte; `_arb` backs off if another master wins |
| `can_frame_tx` | Send a CAN frame |
| `can_frame_rx`, `can_frame_rx_var` | Receive CAN frames with one data byte, or with 0 to 8 |
| `can_error_frame` | Watch for CAN error frames, or send one |
| `usb_ls_token_tx`, `usb_ls_token_tx_eop` | Send a USB low-speed token; `_eop` adds the end of packet |
| `usb_ls_packet_tx` | Send a USB low-speed handshake or data packet |
| `usb_ls_token_rx`, `usb_ls_token_rx_eop` | Receive USB low-speed tokens; `_eop` waits for the end of packet |
| `ws2812_tx` | Drive WS2812 (NeoPixel) LEDs |
| `flag_watch` | Report every time a signal falls |
| `i2c_master` | I2C master with reads, repeated START and clock stretching |
| `onewire_master` | 1-Wire master |
| `ps2_rx` | Receive from a PS/2 keyboard or mouse |
| `midi_tx`, `midi_rx` | MIDI out and in |
| `dmx_tx` | Send DMX512 |
| `dali_tx` | Send DALI |
| `nec_tx` | Send NEC infrared remote-control codes |
| `jtag_master` | JTAG controller |
| the rest of `programs/` | Servo out and in, shift registers, SK6812, LIN, Manchester receive, SWD, I2S, NEC receive, DHT sensors: [section 10](#10-protocol-coverage-matrix-and-concurrency) |

CAN and USB need a transceiver or other outside circuit, and each program has limits: read the comment at the top of
`programs/<name>.sm`.

> Tested on a PC against a fake register map (`python -m unittest discover -s sw/tests`), and examples in simulation.
> **Not tried on a board or under MicroPython.** The board setup (`sw/host/board.py`) is written from the source of Tiny
> Tapeout's SDK and assumes the design is on the board's chip as `tt_um_protocol_emulator`.

### Without the page

Make an image on the computer, then upload it from your own code on the board:

```
python sw/compiler/smimage.py programs/uart_tx.sm uart_tx.json pin_line=P11 bit_rate=115200
```

Save this as `main.py` in the same folder:

```python
import board, protoemu

chip = board.connect()          # selects the design, starts a 60 MHz clock, resets, checks the chip answers
engine = chip.engine(0)         # the chip has engines 0 and 1
engine.load(protoemu.load_image("uart_tx.json"))     # stops the engine, uploads, empties the FIFOs
engine.start()
engine.send(b"hello\r\n")       # waits while the 8-byte transmit FIFO is full
print(engine.status())          # enabled, busy, FIFO flags, rx_overflow
engine.stop()
```

Then copy the library, the board setup and the image to the board, and run it:

```
python -m mpremote cp sw/host/protoemu.py sw/host/board.py uart_tx.json : + run main.py
```

On another board, make the transport yourself: `protoemu.Chip(protoemu.SPITransport(spi, cs_pin))`. The host SPI is
`ui_in[0]` = SCK, `ui_in[1]` = CS_N, `ui_in[2]` = MOSI, `uo_out[0]` = MISO, mode 0, well below a quarter of the chip clock.

Things to know:

* **CAN, USB and WS2812 transmit:** `send()` the whole frame *before* `start()`, or the engine runs out of bytes mid-frame.
  For the next frame, `stop()`, `send()`, `start()`. Before `start()` at most 8 bytes fit.
* **Receiving:** `engine.read(n, timeout_ms=1000)` returns up to `n` bytes, `engine.read_available()` what is waiting
  now. The receive FIFO holds 8 bytes and drops the rest: check `status()["rx_overflow"]`.
* **Pins:** `P0`..`P4` are `ui_in[3..7]` (inputs), `P5`..`P10` are `uo_out[2..7]` (outputs), `P11`..`P18` are
  `uio[0..7]` (both). Open drain only works on `uio`.
* What a program expects from the host (byte order, result bytes) is in the comment at the top of the program.
  Settings are listed at the top of [`sw/compiler/smimage.py`](sw/compiler/smimage.py), the shipped programs' presets in
  [`sw/compiler/presets.py`](sw/compiler/presets.py).

## Table of contents

1. [Goals and how we are judged](#1-goals-and-how-we-are-judged)
2. [Hard constraints](#2-hard-constraints)
3. [Architecture overview](#3-architecture-overview)
4. [The engine: an extended state machine](#4-the-engine-an-extended-state-machine)
5. [The stream-block toolkit](#5-the-stream-block-toolkit)
6. [Writing a protocol](#6-writing-a-protocol)
7. [Timing model](#7-timing-model)
8. [Host interface, memory map, pins](#8-host-interface-memory-map-pins)
9. [Verification and formal proof plan](#9-verification-and-formal-proof-plan)
10. [Protocol coverage matrix and concurrency](#10-protocol-coverage-matrix-and-concurrency)
11. [Optimization plan (done before implementation)](#11-optimization-plan-done-before-implementation)
12. [Area budget](#12-area-budget)
13. [Software stack](#13-software-stack)
14. [Repo layout](#14-repo-layout)
15. [Schedule and phase gates](#15-schedule-and-phase-gates)
16. [Risks](#16-risks)
17. [Open questions](#17-open-questions)
18. [Submission checklist](#18-submission-checklist)

---

## 1. Goals and how we are judged

**As built:** this is the goal list, not the result. Done: UART, SPI mode 0 and I2C master tables; CAN and USB low-speed
pieces; 1-Wire, WS2812, PS/2, JTAG and SWD. Not done: SPI modes 1 to 3 as programs, I2C target, 10BASE-T, the invented
demo protocol. Not every shipped table has a program proof (section 9.4).

The organizers say flexibility is the main criterion: *can the chip be
reprogrammed to support a protocol it was not designed for?* After that: which
protocols are demonstrated, what is unique about the architecture, how it was
designed and verified, and the quality of the write-up. Fewer protocols with a
strong architecture and verification approach is explicitly competitive.

Our bet: **the most verifiable design wins on the criteria that are hardest to
fake** (verification, architecture, write-up) while still being genuinely
reprogrammable.

| Tier | Goal | Why |
|------|------|-----|
| **Must** | UART, SPI (modes 0-3), I2C (100/400 kHz) as *state tables* on a generic engine, with compiler, host loader, tests | Baseline of the challenge |
| **Must** | Chip-level formal proofs that hold for *any* table (section 9) | Our core differentiator |
| **Must** | Program-level proofs for every shipped protocol table | Our core differentiator |
| **Must** | Clean Tiny Tapeout flow, precheck, gate-level sim; architecture and verification docs | Submission requirements |
| **Should** | Concurrent engines (full-duplex UART, SPI + I2C at once); controller and target roles | Called out as a plus |
| **Should** | CAN and USB low-speed (they share bit-stuffing, CRC, resync) | Shows the toolkit generalizes |
| **Stretch** | 10BASE-T Ethernet, 1-Wire, WS2812, JTAG/SWD, PS/2, sniffer mode, one invented demo protocol | Breadth |
| **Not planned** | USB full-speed (12 Mbit: 5 clocks per bit, no margin at 60 MHz) | Only if timing experiments say it works |

## 2. Hard constraints

| Item | Value | Source / note |
|------|-------|---------------|
| Process | IHP 130 nm CMOS5L (sg13g2), 1.2 V core | Tiny Tapeout IHP Verilog template, `main` branch |
| Area | 8x4 tiles = 32 tiles of ~202 x 155 um, ~1.0 mm2 nominal | Organizers suggest ~1K logic cells per tile (~32K cells) |
| Pins | 8 in (`ui_in`), 8 out (`uo_out`), 8 bidir (`uio`) + `clk`, `rst_n` | Digital only; 3.3 V I/O on the board |
| Clock | 60 MHz from the RP2350 (confirmed OK); crystal error ~92 ppm on one measured board | No PLL assumed; an external oscillator is possible for tight-tolerance protocols |
| Pad/mux delay | ~10 ns round trip, ~66 MHz max output (estimates, no silicon yet) | Ceiling on I/O speed |
| State | Lost when deselected; flops do not power up to 0 | Reset path and fast reload are mandatory |
| Flow | Tiny Tapeout RTL-to-GDS plus precheck. Local hardening only via the custom GDS action (CI limit is 6 h) | Do not use our own flow |
| Submission | Public repo: RTL, tests, passing GDS/precheck, architecture + ISA-equivalent docs, toolchain + examples, verification write-up (including AI usage) | |

## 3. Architecture overview

**As built** (the diagram shows the plan): **2 engines** of 32 states each; table words of 51 bits kept in flip-flops;
three output pins per engine chosen through the pin matrix, with no palette; two input pins per engine. There are no
shared flag registers: an engine can read the other's output on `P5`..`P10`. One interrupt output says received bytes are
waiting.

N identical **engines** (default 4, *open*) share a host interface, a table
memory, a pin matrix, and a set of IRQ flags. Each engine is an extended state
machine that drives a private set of stream blocks.

```mermaid
flowchart LR
    subgraph HOST["Demo board: RP2350 (MicroPython)"]
        H1["loader: compiled tables"]
        H2["driver API: write/read bytes, status"]
    end

    subgraph CHIP["ASIC (8x4 tiles)"]
        SPIS["Host SPI slave<br/>(2-FF synchronizers)"]
        REGS["Register file / memory map"]
        TMEM["Table memory<br/>states x ~48 b<br/>(open: flops / latch / SRAM)"]
        subgraph ENG["Engines 0..N-1"]
            E0["Engine 0<br/>EFSM + blocks"]
            E1["Engine 1"]
            E2["Engine 2"]
            E3["Engine 3"]
        end
        FLAGS["Shared flags (8)<br/>cross-engine sync"]
        PINMUX["Pin matrix<br/>per-engine pin groups + OE"]
    end

    PADS["19 protocol pins<br/>(ui_in / uo_out / uio)"]

    H1 -- "table words" --> SPIS
    H2 -- "TX/RX bytes" --> SPIS
    SPIS <--> REGS
    REGS -- "write port" --> TMEM
    REGS <-- "FIFOs, config, status" --> ENG
    TMEM -- "state word read" --> ENG
    ENG <--> FLAGS
    ENG -- "pin out / oe / in" --> PINMUX
    PINMUX <--> PADS
    REGS -- "IRQ" --> SPIS
```

Design principles, in priority order:

1. **Provable first.** Every architectural choice is checked against: *can we
   state this as a property a solver can prove for all inputs?* If not, we
   simplify it.
2. **Deterministic by construction.** Every state always has a successor; there
   are no jumps to computed addresses and no data-dependent fetch.
3. **Time is first-class.** Each state has an explicit dwell, so timing is
   exact and checkable, not an emergent property of instruction counts.
4. **Generic control, specific assists.** The state machine knows nothing about
   UART or CAN. The stream blocks are the smallest set of bit-level transforms
   that link-layer protocols need.
5. **Parameterized everything** (engines, states, counter widths, FIFO depth)
   so area experiments are parameter sweeps, not rewrites.

## 4. The engine: an extended state machine

**As built** (the text and diagram below are the draft): two **4-bit** counters; the tick divider is a **16-bit integer**
(no fraction); no palette; the word is 51 bits, laid out at the top of [`sw/compiler/smc.py`](sw/compiler/smc.py), with
its condition and block-operation codes.

"Extended" means the flowchart has a few small registers (counters) that
conditions can read and actions can write. That avoids the state explosion of a
plain FSM (no need for 8 copies of a state to count 8 bits) while staying finite
and model-checkable.

```mermaid
flowchart TB
    subgraph CTRL["Control"]
        TICK["Tick generator<br/>12.4 fixed-point divider<br/>(per engine)"]
        STATE["State register S"]
        WORD["Current state word<br/>(read from table)"]
        DWELL["Dwell counter"]
        ARCS["Arc evaluator<br/>priority-ordered,<br/>last arc is default"]
    end

    subgraph CNT["Extended registers"]
        C0["Counter C0 (16 b)"]
        C1["Counter C1 (8 b)"]
    end

    subgraph BLK["Stream blocks (section 5)"]
        SH["Shifter + FIFOs"]
        LC["Line coder / stuffer"]
        RS["Edge resync + sampler"]
        CRC["CRC unit"]
        ARB["Arbitration compare"]
    end

    TMEM["Table memory"] -- "S selects word" --> WORD
    STATE --> TMEM
    TICK -- "tick" --> DWELL
    WORD -- "dwell, actions" --> DWELL
    DWELL -- "dwell done" --> ARCS
    CNT -- "zero flags" --> ARCS
    BLK -- "status: edge, empty, full,<br/>mismatch, crc ok, stuff error" --> ARCS
    PINS["pin inputs, shared flags"] --> ARCS
    ARCS -- "next S" --> STATE
    WORD -- "pin action, counter op,<br/>block op" --> CNT
    WORD --> BLK
    BLK --> POUT["pin outputs + OE"]
    RS -- "edge resets divider phase" --> TICK
```

### Execution model

A **state word** (draft, ~48 bits *(est., open)*):

| Field | Bits | Meaning |
|-------|------|---------|
| `dwell` | 5 | Ticks to stay in this state before arcs are evaluated (0 = evaluate immediately) |
| `pin_act` | 3 | Index into a per-engine **palette** of 8 pin patterns (value + OE masks). Indirection keeps words narrow |
| `ctr_op` | 4 | Counter action: none, load immediate, decrement, increment, load from config |
| `blk_op` | 5 | Stream-block command: shift-out bit, sample bit, CRC update, push/pull FIFO, flag set/clear, ... |
| `arc0..arc2` | 3 x 10 | Each arc: `cond`(4) + `next`(6). Evaluated in priority order; arc2 is always the default (unconditional, may point to self = wait) |

Per tick of the engine:

1. **On entry** to a state: apply `pin_act`, `ctr_op`, `blk_op` (one-shot at entry).
2. **Dwell**: stay for `dwell` ticks.
3. **Arcs**: evaluate `arc0`, `arc1`, `arc2` in order; take the first whose
   condition is true. `arc2` is the default, so *exactly one arc is always
   taken*. Waiting for an event is a state whose `arc0` tests the event and
   whose default arc points to itself.

Conditions (4-bit select, 16 choices): always, watched pin high/low, edge on a
watched pin, `C0==0`, `C1==0`, TX FIFO empty/non-empty, RX FIFO full, shared
flag n, shifter empty, bus mismatch (arbitration), CRC residue ok, stuff
violation.

Properties that fall out of this structure (and that we will prove):

* Next state is always in range and always exists (totality).
* A state is never left before its dwell elapses (timing exactness).
* Outputs change only on tick boundaries (no glitches, no mid-bit hazards).
* State, counters, and block state are fully defined after reset.

Minimum state time is **2 clocks** *(open: E6)*, because the next state word is
fetched while the current state dwells.

## 5. The stream-block toolkit

**As built:** NRZI, bit stuffing, CRC up to **16** bits, receive resynchronisation and arbitration loss detection exist.
**Manchester coding and a CRC-32 do not** (the DALI program does Manchester in its states).

The five blocks are the *only* protocol-specific hardware. They are orthogonal,
independently provable, and each is configured by registers and commanded by
`blk_op`.

```mermaid
flowchart LR
    TXF["TX FIFO"] --> SHO["Shifter<br/>(out)"]
    SHO --> ST["Bit-stuffer<br/>(after N equal bits,<br/>insert opposite bit)"]
    ST --> LCO["Line coder<br/>plain / NRZI / Manchester"]
    LCO --> OUTP["pin out + OE"]
    SHO -. "bit stream" .-> CRCB["CRC unit<br/>width <= 32, poly/init/xorout/reflect<br/>residue check"]
    OUTP -. "drive value" .-> ARBC["Arbitration compare<br/>drive vs sampled,<br/>checked at sample point"]

    INP["pin in"] --> RSM["Edge resync + sampler<br/>2-FF sync, edge detect,<br/>sample-point control"]
    RSM --> DST["Decoder / de-stuffer<br/>(NRZI, Manchester, stuff check)"]
    DST --> SHI["Shifter<br/>(in)"]
    SHI --> RXF["RX FIFO"]
    DST -. "bit stream" .-> CRCB
    RSM -. "sampled value" .-> ARBC
    RSM -- "re-align divider phase" --> DIVP["engine tick divider"]
```

| Block | What it does | Protocols it unlocks |
|-------|--------------|----------------------|
| **Shifter + FIFOs** | Serialize/deserialize a word, MSB- or LSB-first, with bit count and FIFO handshake to the host | All |
| **Bit-stuffer / de-stuffer** | Insert an opposite bit after N equal bits (N configurable: 5 or 6), strip on RX, flag stuff violations | USB, CAN |
| **Line coder / decoder** | Plain, NRZI, Manchester (both polarities) | USB-LS, 10BASE-T, 1-Wire, IR |
| **Edge resync + sampler** | Synchronize inputs, detect edges, re-align the divider phase to an incoming edge, sample at a configurable point in the bit | UART RX, CAN, USB-LS RX, Ethernet RX |
| **CRC unit** | Any width up to 32, configurable polynomial/init/xorout/reflection, residue check | CAN-15, USB-5/16, Ethernet-32, 1-Wire-8, SMBus PEC |
| **Arbitration compare** | Compare the driven value against the sampled value; raise `mismatch` | CAN arbitration, I2C multi-master, 1-Wire |

Open design questions per block are experiments E4/E5 (shared vs per-engine).
A block that does not fit is cut *with its protocols* (see section 12).

## 6. Writing a protocol

**As built:** there is no `config` or `counter` directive and there are no `.spec` files; spec monitors are Verilog under
`formal/`. Settings such as the tick period are given to the image builder. The example below is the draft syntax; for the
real thing read [`programs/uart_tx.sm`](programs/uart_tx.sm).

A protocol is a source file in a small state-machine language (`.sm`). The
compiler turns it into table words, palette entries and register settings, and
runs the program-level checks (section 9) before it ever touches hardware.

Illustrative UART 8N1 transmitter, 8 ticks per bit:

```
program uart_tx
  config   tick_div 65            # 60 MHz / 65 / 8 = 115 385 baud
  config   shift lsb_first, width 8
  counter  c0 : 4

  state IDLE  { dwell 1;  pins line=1;
                on tx_nonempty -> START;  else -> IDLE }
  state START { dwell 8;  pins line=0;  pull; c0 = 8;
                else -> DATA }
  state DATA  { dwell 8;  shift_out line;  c0--;
                on c0 == 0 -> STOP;  else -> DATA }
  state STOP  { dwell 8;  pins line=1;
                else -> IDLE }
```

Each `.sm` program ships with a **spec monitor** (`.spec`): a small declarative
description of what correct behaviour looks like on the wire (e.g. "start bit =
low for one bit time, then 8 data bits LSB first, then high for one bit time").
The same monitor is used by the cocotb simulations *and* by the formal proofs.

An invented protocol is the same process: write `.sm` + `.spec`, compile, run
the checker, load it. The competition-facing demo of flexibility will be one
deliberately made-up protocol written without any chip changes.

## 7. Timing model

**As built:** the divider is a whole number of clocks, so rates are rounded to it. The shipped CAN programs use 8 ticks a
bit, which cannot make 1 Mbit/s from 60 MHz (7.5 clocks a tick). 10BASE-T is not supported.

`bit time = divider (clocks/tick) x dwell (ticks)`. At 60 MHz:

| Protocol | Rate | Divider | Ticks/bit | Result |
|----------|------|---------|-----------|--------|
| UART | 115200 | 65 | 8 | 115 385 baud (+0.16 %) |
| UART | 9600 | 782 | 8 | 9 591 baud |
| SPI | 1 MHz | 15 | 2 states x 2 ticks | exact |
| SPI | ~15 MHz | 1 | 2 states x 2 clocks | limited by the 2-clock minimum state time |
| I2C | 100 kHz | 60 | 10 per SCL period | exact |
| I2C | 400 kHz | 15 | 10 per SCL period | exact |
| CAN | 500 kbit | 15 | 8 (sample at tick 6, 75 %) | exact |
| CAN | 1 Mbit | 15 | 4 | exact |
| USB low-speed | 1.5 Mbit | 5 | 8 | exact; RX uses edge resync |
| 10BASE-T | 10 Mbit | 3 | 2 (half-bits) | exact; needs the Manchester coder and a clean clock |

The 12.4 fixed-point divider keeps odd baud rates within ~0.1 %. The tick
generator is itself a formal target (section 9, P4).

## 8. Host interface, memory map, pins

**As built:** the registers are 7-bit addresses, one per chip-select, listed at the top of
[`src/host_regs.v`](src/host_regs.v) and summarised in [`docs/info.md`](docs/info.md); the memory map below was not built.
The pin map is as shown. Keep SCK at a sixth of the chip clock or slower: at a quarter, reads can come back one bit
late (section 9.4).

### Pin map (draft)

| Pin group | Use |
|-----------|-----|
| `ui_in[0]`, `ui_in[1]`, `ui_in[2]` | Host SCK, CS_n, MOSI |
| `uo_out[0]` | Host MISO |
| `uo_out[1]` | Host IRQ |
| `ui_in[7:3]`, `uo_out[7:2]`, `uio[7:0]` | **19 protocol pins** assigned to engines through the pin matrix |

Open-drain and tri-state protocols (I2C, 1-Wire, shared SPI MISO) must use
`uio` pins; the matrix supports per-pin OE. *(open: share `uio` with the host
link to free five more protocol pins.)*

### Host SPI

Mode 0. SCK, CS and MOSI cross into the 60 MHz domain through 2-FF
synchronizers and are edge-detected; **host SCK is never a clock inside the
chip**. That keeps STA simple and makes the CDC a small, provable block.
Host SCK is limited to ~15 MHz.

**Table writes are only accepted while the target engine is disabled** (or
into a shadow bank): a running engine can never see a half-written word. This
is a formal property (P10).

### Memory map (draft)

| Range | Contents |
|-------|----------|
| `0x000-0x1FF` | Table memory write/read (states x 48 b, packed into 16-bit host words) |
| `0x200 + 0x40*n` | Engine n config: tick divider, pin groups, palette, shifter/coder/CRC/stuffer config, counter init; control: enable/reset/single-step; status: state, counters, FIFO levels |
| `0x2xx` | Engine n TX FIFO write, RX FIFO read |
| `0x300` | Shared flags, global enable, chip ID and version |

Reloading a full set of tables takes well under a millisecond, so "state lost on
deselect" is not a problem.

## 9. Verification and formal proof plan

Verification is organized in **three nested levels**, each with a different
tool and a different kind of guarantee. **Sections 9.1 to 9.3 and 9.5 are the
plan; section 9.4 is what exists.** Every claim about results in this README
carries one of three labels:

* **proved**: unbounded (k-induction). Holds for runs of any length, for all
  inputs the harness leaves free, under the assumptions written in it.
* **bounded**: every input combination, but only up to a fixed depth or size.
* **tested**: particular inputs only (simulation, a solver run on fixed vectors,
  or a cover trace showing that something is reachable).

```mermaid
flowchart TB
    L3["Level 3: Program proofs<br/>Each shipped protocol table meets its spec<br/>(on the real RTL with the table fixed)"]
    L2["Level 2: Block proofs<br/>Each stream block equals its reference spec"]
    L1["Level 1: Engine proofs<br/>Chip is correct for ANY table contents"]
    L0["Level 0: Implementation checks<br/>Netlist equals RTL, gate-level sim, X-propagation"]

    L3 --> L2 --> L1 --> L0
    S["Spec sources:<br/>engine golden model (engine_ref.sv),<br/>block reference models,<br/>protocol .spec monitors"] --> L1
    S --> L2
    S --> L3
```

### 9.1 Level 1: engine proofs (hold for every table)

The table memory is an unconstrained constant (`anyconst`: the hardware only lets
it change while the engine is in reset); the proof must hold for
all possible contents and all pin/host input sequences within stated
assumptions.

| ID | Property |
|----|----------|
| P1 | **Reset determinism**: after `rst_n`, every state-holding flop is defined. No dependence on power-up values |
| P2 | **Totality**: next state is always valid and exactly one arc is taken |
| P3 | **Dwell exactness**: a state is not left earlier or later than `dwell` ticks plus arc evaluation |
| P4 | **Tick generator**: ticks occur at the programmed ratio; error bounded; no dropped or doubled tick |
| P5 | **Output timing**: pins/OE change only on tick boundaries; the pin matrix never has two drivers on one pin for a legal configuration |
| P6 | **FIFO invariants**: no overflow/underflow; data order preserved |
| P7 | **Counter semantics**: defined behaviour at 0 and at the maximum; zero flags correct |
| P8 | **Host safety**: table writes cannot corrupt a running engine (P10 below); CDC synchronizers behave as specified |
| P9 | **Equivalence to the golden model**: the optimized engine matches a simple, unoptimized behavioural model on all inputs (miter, k-induction or bounded to a documented depth) |
| P10 | **Composition**: two engines linked by shared flags cannot corrupt each other; flag set/clear/wait semantics hold |

### 9.2 Level 2: stream-block proofs

| Block | Proof against reference |
|-------|------------------------|
| CRC | Equals a bitwise reference LFSR for any width/poly/init/reflection in range; residue check matches the standard residue |
| Stuffer/de-stuffer | De-stuff(stuff(x)) = x for all bit strings (bounded length); the stuff rule (never more than N equal bits in a row) always holds on the output |
| NRZI / Manchester | Encode-decode round trip; transition rules; output never glitches |
| Resync/sampler | Sampling point is within the specified window relative to the last edge; phase correction bounded |
| Arbitration | `mismatch` is raised if and only if the driven value differs from the sampled value at the sample point |

### 9.3 Level 3: program proofs (per protocol)

Two layers, planned to run automatically in the compiler and CI:

1. **Graph checks (fast, Python):** every state is reachable; every arc target
   exists; each state has a default arc; no unreachable or dead states; no
   state can loop forever without either an environmental wait or a progress
   counter; palette and config values are within hardware limits.
2. **Behavioural proofs on the real RTL (SymbiYosys):** the engine RTL is
   instantiated with the compiled table *fixed as constants*. The protocol's
   `.spec` monitor is compiled to assertions over the pins and FIFOs. We prove,
   under documented environment assumptions. Target properties (status in 9.4):

| Protocol | Example property |
|----------|-----------------|
| UART TX | For any byte pulled from the TX FIFO, the line shows exactly: one low bit time, 8 data bits LSB first, one high bit time, each of the programmed length |
| SPI (mode m) | For any byte, SCK idles at CPOL; MOSI changes only on the correct edge; MISO is sampled on the opposite edge; exactly 8 clocks per byte; CS framing respected |
| I2C | Start/stop conditions only when SCL is high; SDA changes only while SCL is low otherwise; never drives SDA high-strong (open-drain only); ACK/NACK sampled at the right time |
| CAN | Stuffing rule holds on the wire; CRC field matches the frame; transmitter backs off exactly on losing arbitration |
| USB-LS | NRZI + stuffing on the wire; SYNC/EOP patterns correct; CRC5/CRC16 correct |
| Any | Program never deadlocks given its environment assumptions; every FIFO push/pull is matched |

Because the proof runs on the *actual RTL*, it covers the hardware that gets
fabricated, not an abstraction of it.

### 9.4 What is proved and what is tested

Labels as defined at the top of this section. A shorter, fuller account with assumptions is
[docs/verification.md](docs/verification.md). The formal jobs live in `formal/`
and run in CI (`.github/workflows/formal.yaml`); `test/` holds the cocotb suite.

**Engine and blocks (any program table)**

| Claim | Status | Where |
|-------|--------|-------|
| `engine_slice` matches a golden model: state, dwell, counters, pins, shift registers, transmit and receive paths, host handshakes, resync; any table, settings and inputs | **proved**, at 4 and 32 states (the chip has 32) | `formal/engine` |
| The received byte, stuff error, CRC, bytes pushed and data-bit count match a reference receiver written from the protocol rules | **proved**, 4 states | `formal/rx_engine` |
| Stuffing: no run longer than the limit on the wire, round trip returns the data, violations flagged; NRZI round trip | **proved** | `formal/blocks` |
| A whole frame through `tx_pipeline` and `rx_pipeline` comes back with the same data and a good CRC (11-bit USB, 12-bit CAN) | **bounded**: all data, these lengths only | `formal/blocks` |
| CRC-15/CAN, CRC-5/USB, CRC-16/USB give the published check values | **tested** | `formal/blocks` |

The golden model was written inside this project from the word layout, with the
RTL at hand. It is a second, simpler description of the engine, not an
independent specification. One behaviour it records: reset applies state 0's pin
actions but not its counter or block operation.

Against the planned properties P1 to P10 (9.1), for `engine_slice` only: P1
(reset), P2 (totality), P3 (dwell), P5 (pins change only on ticks), P7
(counters) and P9 (golden model) are **proved** through the model above. P4
(tick generator), P6 (FIFOs), P8 (host safety and synchronizers) and P10 (two
engines and shared flags) are not proved; the cocotb suite exercises parts of
them (**tested**). Host SPI, registers, FIFOs and the pin matrix have their own proofs (table below); table memory is
**tested** only.

**Programs (the real engine with a fixed table)**

| Program | Claim | Status |
|---------|-------|--------|
| `uart_tx` | Wire matches the 8N1 frame for every byte sequence and tick pattern | **proved** |
| `spi_master_mode0` | Mode 0 framing, MOSI data, received byte equals sampled MISO | **proved** |
| `i2c_master_write1` | Start, data, ACK/NACK, stop for every byte and target response inside the ACK slot; no clock stretching | **proved** |
| `i2c_master_arb` | The same, plus release of the bus on lost arbitration | **proved** |
| `uart_rx` | For any waveform: glitch rejection, sample instants, byte delivered (bit-reversed) only with a high stop bit, framing-error flag | **proved** |
| `spi_peripheral_mode0` | Both directions against a mode 0 controller with SCK levels of 4 ticks or more and replies queued 8 ticks ahead; whole bytes only (no chip select) | **proved** |
| `can_frame_tx` | Every bit from start of frame to the last CRC bit, stuff bits, arbitration, result byte | **proved** |
| `can_frame_rx_var` | After which data bit each byte is delivered, for any waveform and length | **proved** |
| `usb_ls_token_rx`, `usb_ls_token_rx_eop` | After which data bit each byte is delivered, its contents, the CRC-5 and stuff status, for any waveform; the `_eop` program reports status only after SE0 | **proved** |
| `usb_ls_token_tx` | Line levels equal the Python model's for six tokens covering every place a stuff bit can fall | **bounded** |
| `i2c_master` | Every command against the I2C pin rules, for any behaviour of the bus | **proved** |
| `ws2812_tx`, `sk6812_tx` | The waveform for every byte sequence, host timing and tick pattern | **proved** |
| `hc595_tx`, `hc165_rx`, `i2s_tx` | The shift clock, latch or word select and data (see section 10) | **proved** |
| `servo_tx`, `servo_rx` | The pulse width for every value; one byte per input pulse | **proved** |
| `nec_rx`, `dht_rx` | Every result byte and marker for every waveform within the stated limits | **proved** |
| `midi_tx`, `midi_rx` | Tables identical to the UART tables, so the UART proofs apply | **proved** |
| `can_frame_rx`, `flag_watch`, `can_error_frame`, `usb_ls_packet_tx`, `usb_ls_token_tx_eop`, `dali_tx`, `dmx_tx`, `i2s_rx`, `jtag_master`, `lin_tx`, `manchester_rx`, `nec_tx`, `onewire_master`, `ps2_rx`, `swd_master` | Behaviour in the cocotb suite | **tested** |

The receive proofs say what is delivered for whatever arrives. That the sampling
points sit inside each bit of a real waveform, including a sender off by a few
percent, is **tested** only. Known limit: `usb_ls_token_rx` does not look for the
end of packet, takes the following SE0 as a new packet and delivers extra bytes;
use `usb_ls_token_rx_eop`.

**Vacuity and mutation checks.** An assertion says nothing about a design that never gets to it, so:
`formal/vacuity.sh` turns every program into one that does nothing and requires its suite to fail outright; both CAN
jobs have to carry a whole frame; the block jobs run their covers and have a deadline for the end of the frame. The
engine, UART receive, SPI peripheral, CAN, USB receive, USB transmit and host jobs, among others, rebuild deliberately
broken engines, programs or host blocks on every run and fail if one passes. A broken program that only ends as
`UNKNOWN` (the induction step breaks) is weak evidence; the UART receive, SPI peripheral, CAN and USB receive mutants
must also fail on scripted traffic run from reset, except one USB mutant (status on D- low instead of SE0), which
behaves correctly on every well-formed packet. Elsewhere `UNKNOWN` is still accepted. SymbiYosys does not check
assertions in cover mode, so harnesses with assertions are also run bounded. The other mutation results quoted in
section 11 were run by hand once.

**Outside formal**

| Claim | Evidence |
|-------|----------|
| Protocol works against a peer | **tested**: cocotb against Python models. No real device |
| The whole chip matches a cycle-accurate Python model on every output pin, every clock, under seeded random tables, data, timing and host traffic over SPI | **tested**: `test/run_random.py`. The model was written from this RTL, so it catches disagreement between two descriptions, not a wrong intention. `test/mutate_random.py` breaks twelve lines of the RTL and expects the test to catch each. The model does not include the protocol detector, and **the test currently fails as shipped** ([docs/verification.md](docs/verification.md), section 4) |
| Fixed defect | `byte_fifo` once computed `full` at the wrong width, so a full FIFO could accept a ninth byte and overwrite the oldest. Fixed; the proofs below cover it |
| Host link: the SPI slave turns SPI mode 0 traffic into register accesses and returns the register value, for any bytes and any timing with SCK levels of 3 chip clocks or more (10 MHz at 60 MHz) | **proved**, `formal/host`. Metastability is not modelled. With levels of 2 clocks (the ~15 MHz quoted in section 8) reads come back one bit late |
| Register map: every register, every read, pulses go to the selected engine only, a running engine's table is never written | **proved**, `formal/host` |
| Pin matrix routes as its header says, for every pin assignment | **proved**, `formal/host` |
| `byte_fifo` is a queue: level, empty, full, oldest byte, sticky overflow | **proved**; the proof fails, as it should, on the original source |
| The tests reach the code: every line and branch of the `always` blocks in `src/`, and 7274 of 7284 bits toggled both ways (the other 10 are constants) | **measured**, random and directed sessions, `test/coverage_icarus.py`. Conditional operators are not measured. These counts are older than the pulse-width timer and the detector |
| Silicon matches RTL | Only the gate-level test job of the Tiny Tapeout flow (**tested**, where that job passes). No netlist equivalence yet |
| Timing at 60 MHz closes | STA from the Tiny Tapeout flow; not a claim of the proofs |
| Pad speed and jitter | Assumed from Tiny Tapeout estimates; no silicon data |

### 9.5 Simulation, coverage and process (plan)

| Layer | Tool | What |
|-------|------|------|
| Lockstep | cocotb + Python reference model | RTL vs the Python model on random tables and random stimulus, per-tick comparison of state, counters, pins |
| Protocol sims | cocotb with independent peer models (UART, SPI, I2C, CAN, USB-LS, Ethernet) | The emulator talks to a peer that was *not* written from our spec; both roles |
| Assembler/compiler | pytest + fuzzing | Round trips, error handling, malformed inputs |
| Mutation testing | Yosys/Verilator mutants | Insert faults into RTL; the test and proof suite must catch each. Reports the suite's real strength |
| Coverage | Verilator + cocotb coverage | State/arc/condition/block-op coverage, closure targets per engine |
| Gate-level | cocotb on the post-PnR netlist | Same tests, X-propagation from power-up |
| Netlist equivalence | Yosys `equiv` | RTL vs synthesized netlist |
| CI | GitHub Actions | Lint, unit tests, compiler tests, **proofs on every push (time-boxed)**, Tiny Tapeout GDS flow |

How AI was used is described in [`docs/ai-usage.md`](docs/ai-usage.md), as the competition asks. The mutation checks that
exist are listed in 9.4; not every property has one.

**Design for provability.** The solver budget is a design constraint. Experiment
E9 checks early that the golden-equivalence and program proofs finish in CI
time; if they do not, the engine is simplified until they do.

## 10. Protocol coverage matrix and concurrency

**As built:** there are **two** engines, so two channels at once, not four. SPI has mode 0 programs only. 1-Wire, WS2812,
PS/2, JTAG and SWD, listed as "if time", have programs tested in simulation; of these only WS2812 has a proof. The combinations under
"How many peripherals at once" assumed four engines.

### Matrix (target; Proof and Sim columns show today's status, labels as in section 9)

| Protocol | Tier | Blocks used | Engines | Pins | Proof | Sim vs independent peer |
|----------|------|-------------|---------|------|-------|-------------------------|
| UART (TX, RX) | Must | shifter, resync | 1 each | 1 each | TX and RX proved | tested |
| SPI controller (0-3) | Must | shifter | 1 | 3 + CS per device | mode 0 proved | mode 0 tested |
| SPI target | Should | shifter, resync | 1 | 4 | mode 0 proved (no chip select) | mode 0 tested |
| I2C controller | Must | shifter, resync, arb | 1 | 2 | write proved | tested |
| I2C target | Should | shifter, resync | 1 | 2 | planned | planned |
| CAN | Should | stuffer, CRC, resync, arb | 1 | 2 | TX, variable RX proved | tested |
| USB low-speed | Should | NRZI, stuffer, CRC, resync | 1 | 2 | token RX proved, TX tested | token tested |
| 10BASE-T | Stretch | Manchester, CRC-32, resync | 2 | 4 | if time | if time |
| 1-Wire, WS2812, PS/2, JTAG/SWD | Stretch | basic + CRC-8 / coder | 1 | 1-5 | if time | if time |
| Invented demo protocol | Should | any | 1 | any | planned | planned |

### Programs added after the first set

Each is a file in `programs/` with a cocotb test in `test/test.py` (**tested**). Some also have a program proof on
the engine RTL (**proved**): UART receive and the SPI peripheral (section 9.4), and, in their own folders under `formal/`:
* `formal/ws2812`: the WS2812 and SK6812 waveform for every byte sequence, host timing and tick pattern.
* `formal/hc595`: every byte clocked MSB first, the data held while the clock is high, the latch only after the Nth byte.
* `formal/servo`: a pulse of exactly 521 + 2 x value ticks for every value, then 8209 ticks low.
* `formal/midi`: the MIDI tables are identical to the UART tables, so the UART proofs cover them.
* `formal/i2c_full`: every command of the I2C master against the pin rules (data bits, ACK and NACK, START and STOP,
  clock stretching, minimum clock times), for any behaviour of the bus.
* `formal/servo_rx`: one byte per pulse, equal to its length in ticks, for every waveform (levels of 3 ticks or more).
* `formal/nec_rx`: every result byte and frame marker, for every waveform (levels of 4 ticks or more) and threshold.
* `formal/dht_rx`: the start signal, every result byte and timeout marker, for every waveform (levels of 4 ticks or more).
* `formal/hc165`: the load pulse, 8 clock edges a byte and the bytes read, for every input waveform.
* `formal/i2s_tx`: the bit clock, word select and data bits for every byte sequence and host timing.
* `formal/onewire`: reset, slot and sample timing and the bytes read, for any behaviour of the bus.
* `formal/ps2_rx`: the parity and stop checks and the byte read for an in-spec device, and recovery to idle for any waveform.
A broken copy of the program counts as caught only with a counterexample from reset (`formal/progkit`).
CI runs these twelve in the `program-proofs` job of `formal.yaml`. The other programs have no proof.
The details of the wiring and of the host bytes are in each file's header.

**UART receive** (`uart_rx.sm`)
* Supported (**tested**; the sampling instants and delivery are **proved**): 8N1, 8 ticks per bit, back-to-back frames, sender about 3 % fast or slow, short start glitches ignored.
  A bad stop bit drops the byte and pulls the `line` pin low until the next good start bit.
* Not supported: parity, other word lengths, more than one sample per bit, an error report in the receive FIFO. Bytes
  arrive bit-reversed.

**SPI peripheral** (`spi_peripheral_mode0.sm`)
* Supported (**proved** at the engine's inputs, **tested** at the pins): mode 0, 8 bits MSB first, full duplex (reply bytes
  from the transmit FIFO, 0x00 when empty), SCK half period of at least 4 ticks plus 2 clocks of pin synchronizer.
* Not supported: **chip select** (an engine has only two inputs, so bytes are framed by counting SCK pulses and MISO is
  never released), modes 1 to 3.

**USB low-speed transmit** (`usb_ls_packet_tx.sm`, `usb_ls_token_tx_eop.sm`)
* Supported (**tested**): DATA packets with 0 to 8 bytes (CRC16, bit stuffing) and handshakes in one program; tokens (CRC5) in the
  other; both end with SE0 SE0 J. CRC16 needs the engine's CRC registers set by the host.
* Outputs are the D- level, an SE0 flag and a driver enable. Two differential pins need a transceiver with a force-SE0
  input or two gates: the chip cannot drive the complement of an NRZI line by itself.
* Not supported: automatic replies to the host's packets, retries, data toggle, keep-alive, suspend. Loading another
  program means disabling the engine, so tokens and data packets are not available at the same time on one engine.

**CAN transmit and receive** (`can_frame_tx.sm`, `can_frame_rx_var.sm`): limits found by the tests
* The host queues a frame while the transmitter is disabled. The transmitter does not wait for an idle bus or keep the
  intermission, and it does not retry by itself after losing arbitration.
* The receiver flags a stuffing error in its status byte but does not abort the frame, so after such an error the bytes
  delivered can be wrong in content and number.

**CAN error frames** (`can_error_frame.sm`)
* Supported (**tested**): reports a 6-bit dominant flag followed by an 8-bit recessive delimiter; sends an active error flag when
  the host writes a byte. Can share the bus with a receiver or transmitter on the other engine.
* Not supported: raising a flag on a stuff, CRC, form or bit error (the programs have no condition for those, and the
  host is too slow to do it in time), error counters, error-passive and bus-off states. Overload frames look like error
  frames.

**WS2812 LED strip** (`ws2812_tx.sm`)
* Supported (**tested**): 0.4 us / 0.8 us high pulses with a 1.2 us bit at 60 MHz, any number of bytes as long as the host keeps the
  transmit FIFO fed.
* Not supported: timing of the latch gap (the host waits), RGBW-specific handling (it is just bytes), reading back.

**I2C master with reads** (`i2c_master.sm`)
* Supported (**proved** at the pins, **tested** against a model device): the host builds transactions from START, write,
  read with ACK or NACK, and STOP, so any number of bytes, repeated START and register reads work; clock stretching is
  honoured.
* Not supported: arbitration, stopping by itself on a NACK. It uses all 32 states. `i2c_master_write1` and
  `i2c_master_arb` also have proofs. After losing arbitration, `i2c_master_arb` starts the next queued byte at once: it
  does not wait for the winner's STOP and it has no clock synchronisation, so the host must wait for a free bus.

**1-Wire master** (`onewire_master.sm`)
* Supported: standard-speed reset with presence detect, byte exchange, single time slots (for a ROM search).
* Not supported: overdrive speed, strong pull-up for parasite power, CRC-8. Read bytes arrive bit-reversed.

**PS/2 receive** (`ps2_rx.sm`)
* Supported: frames from a keyboard or mouse at 10 to 16.7 kHz; a frame with wrong parity, a bad stop bit or a stopped
  clock is dropped and the receiver stays aligned.
* Not supported: commands to the device (so no resend request), clock inhibit. Bytes arrive bit-reversed.

**DALI transmit, Manchester code** (`dali_tx.sm`)
* Supported: 16-bit forward frames at 1200 bit/s with stop condition and settling time. Uses a second pin as a
  scratch bit (leave it unconnected).
* Not supported: backward frames, collision detection, frames of other lengths.

**MIDI** (`midi_tx.sm`, `midi_rx.sm`)
* Supported: 31250 bit/s 8N1 in both directions (the UART programs under their own names, so the host tools know the
  speed), one engine each.
* Not supported: any message parsing. Received bytes arrive bit-reversed.

**DMX512 transmit** (`dmx_tx.sm`)
* Supported: BREAK, mark-after-break, start code and up to 512 slots, 8N2 at 250 kbit/s; the host sends the packet in
  chunks of 1 to 15 slots.
* Not supported: receiving, RDM; the host keeps to the minimum packet time.

**NEC infrared transmit** (`nec_tx.sm`)
* Supported: the 38 kHz carrier, leader, data bytes and final burst on one engine. Uses a second pin as a scratch bit.
  The leader is 9.3 ms (nominal 9).
* Not supported: repeat codes, the frame period (the host waits).

**JTAG controller** (`jtag_master.sm`)
* Supported: any TAP navigation (TMS bit strings) and register shifts of any length in pieces of up to 8 bits, with
  TDO read back.
* Not supported: TRST, SWD. Read bits arrive first-bit-on-top in the result byte.

**RC servo** (`servo_tx.sm`)
* Supported (**tested**): 1 to 2 ms pulses in 256 steps, one host byte per frame, about 58 frames a second.
* Not supported: holding a position without the host, more than one servo per engine.

**Shift-register outputs** (`hc595_tx.sm`)
* Supported (**tested**): 74HC595 chains of 1 to 15 bytes per update, latched after the last byte. Through a 595 this also
  drives a character LCD (HD44780, tested against a model) and other parallel parts; an LCD with an I2C backpack uses
  `i2c_master` instead. The host forms the LCD's nibbles and waits out its instruction times.
* Not supported: an HD44780 wired directly (it needs at least 6 outputs; an engine has 3).

**Shift-register inputs** (`hc165_rx.sm`)
* Supported (**tested**): 74HC165 chains of 1 to 15 chips, all inputs loaded together.
* Not supported: reading on its own (the host asks each time); longer than 8 chips needs the host to read while it runs.

**SK6812 LED strip** (`sk6812_tx.sm`)
* Supported (**tested**): 0.3 us / 0.6 us high pulses with 0.83 us / 0.53 us low, RGB or RGBW.
* Not supported: WS2811 at 400 kHz (needs its own dwell times; not written).

**LIN master** (`lin_tx.sm`)
* Supported (**tested**): break, delimiter, sync, identifier, data and checksum at any LIN bit rate. Responses are
  received by `uart_rx` on the other engine, which drops the break.
* Not supported: answering as a slave (the host is too slow to start the response), identifier parity and checksum
  in hardware, break detection as a reported event.

**Manchester / DALI receive** (`manchester_rx.sm`)
* Supported (**tested**): frames of whole bytes, resynchronised on every bit, sender up to 10 % fast or slow; a frame
  with another number of bits is marked. Receives DALI backward and forward frames.
* Not supported: 10BASE-T (6 clocks per bit at 60 MHz is too fast for the engine), a separate frame-start marker.

**SWD host** (`swd_master.sm`)
* Supported (**tested** against a model target): any sequence of bit writes and reads up to the host's needs: line reset,
  the switch from JTAG, DP and AP transfers. Needs one resistor between `line` and SWDIO.
* Not supported: whole transfers in hardware (they need about 49 states, more than the 32 there are), so acknowledge,
  parity and retries are host software and each piece costs an SPI round trip.

**I2S transmit** (`i2s_tx.sm`)
* Supported (**tested**): 16-bit stereo master at 46.875 kHz (other rates by the tick period), an even bit clock.
* Not supported: 24 or 32-bit slots, a master clock output, slave mode. The host must keep the FIFO fed.

**I2S receive** (`i2s_rx.sm`)
* Supported (**tested**): 16-bit stereo master for a microphone or ADC, 45.45 kHz (the bit clock pauses one tick after each byte).
* Not supported: 24 or 32-bit slots (most MEMS microphones ask for 64 clocks a frame), slave mode, a gap-free bit clock
  (2 extra ticks at each byte). Overrun loses the frame alignment.

The next three use the pulse-width timer. The host library sets its registers from the settings `pulse_long`,
`pulse_timeout` and `pulse_rx` (the presets carry the values; `key=value` settings override them).

**Servo / PWM input** (`servo_rx.sm`)
* Supported (**tested**): the width of every high pulse, one byte each, in ticks (8 us: a 1 to 2 ms servo pulse reads 125
  to 250), up to 255.
* Not supported: the period or duty cycle of a signal (only high times), pulses under 3 ticks, widths over 255 ticks.

**NEC infrared receive** (`nec_rx.sm`)
* Supported (**tested**, timing 15 % off either way): NEC frames from a receiver module, repeat codes, short noise bursts
  ignored, a damaged length reported.
* Not supported: other remote-control codes (RC5, Sony), checking the inverted bytes (the host does that).

**DHT11 / DHT22 temperature and humidity** (`dht_rx.sm`)
* Supported (**tested** against a model sensor): the 20 ms start signal, the 40 bits, no answer or a cut-off answer
  reported by a short result.
* Not supported: checking the checksum (the host does that), waiting out the sensor's 1 to 2 s between readings.

### How many peripherals at once

The limit is **engines** (concurrent channels) and **pins**, not "devices":

| Peripheral | Pins | Engines |
|------------|------|---------|
| UART full duplex | 2 | 2 |
| UART TX only | 1 | 1 |
| SPI controller | 3 + 1 CS per extra device | 1 |
| I2C controller (any number of addressed devices) | 2 | 1 |
| CAN (external transceiver) | 2 | 1 |
| USB low-speed | 2 | 1 |
| 10BASE-T | 4 | 2 |
| 1-Wire / WS2812 | 1 | 1 |

With four engines there are four concurrent channels. A bus protocol (I2C,
1-Wire, SPI with chip-selects) serves many devices per channel. Example
combinations: 1 full-duplex UART + 1 SPI bus + 1 I2C bus (~10 pins, 4 engines);
CAN + USB-LS + I2C + TX-only UART log (~7 pins, 4 engines). Engine count is
decided by E2 and recorded here.

## 11. Optimization plan (done before implementation)

"Optimization first" means the first days decide the architecture with
measurements. Experiments run on **parameterized stub RTL**, through Yosys and,
where needed, the real Tiny Tapeout/LibreLane flow.

| ID | Question | Method | Gate / decision |
|----|----------|--------|-----------------|
| **E0** | What do primitives cost in sg13g2? | Synthesize empty template, register, mux, counter, FIFO; read liberty areas | Replace every *(est.)* in section 12 |
| **E1** | **Table memory implementation** (biggest area item): flops vs latches vs IHP SRAM macro; with and without the palette trick | Synthesize N x 48 b three ways; check STA (latch gating) and precheck/power-stripe effort for a macro | Smallest option that passes precheck. A macro is worth it only if it frees > 2K cells |
| **E2** | Engines x states-per-engine x word width | Sweep (3-5 engines, 16-64 states, 36-52 b words); check against real program sizes from Phase 1 | Max engines that fit at <= 65 % utilization |
| **E3** | Counter widths, FIFO depth, shifter width | Sweep against Must/Should programs | Smallest widths that run all programs unchanged |
| **E4** | Stream blocks: shared vs per engine (CRC, stuffer, coder) | Area vs which protocols need concurrent use | Share a block only if it never blocks a concurrent protocol in the coverage matrix |
| **E5** | Pin matrix: crossbar vs grouped windows | Area and timing of mux trees for 19 pins x N engines | Grouped windows unless a protocol needs arbitrary pins |
| **E6** | Timing: table read -> arc evaluate -> next state at 60 MHz; confirm 2-clock minimum state time | OpenSTA on the stub, default SDC | Slack >= 10 %. Fallback: deeper pipeline and a 3-clock minimum |
| **E7** | Routability/utilization | Full Tiny Tapeout flow at 8x4 with the stub | <= 65 % utilization, no congestion failure |
| **E8** | Power-up/deselect behaviour | Gate-level sim from power-up with X-propagation | Every flop defined by `rst_n` alone |
| **E9** | **Proof feasibility**: solver time for P2/P3/P9 and one program proof (UART TX) | SymbiYosys with several solvers on the stub | Proofs finish within the CI budget; else simplify the engine |

### Phase 0 results so far

* **Baseline flow (placeholder design on `686120c`):** `test`, `docs`, `gds`, `gl_test` and **`precheck` (all 10 checks) pass**,
  which meets the first Phase 0 gate (empty 8x4 design through the full flow). Whole run: 1 h 21 min. `gds` took **57 min** for a 79-cell design at 8x4 (0.07 % utilization, ~95K fill
  cells), so the flow time is dominated by die size, not logic. Budget for iteration time and the 6 h CI limit
  (risk table). The `viewer` job fails only because GitHub Pages is not enabled for the repo.
* **E9 (proof feasibility), control path: feasible.** The experiment proved a stub engine equal to a golden model for
  every table (**proved**, z3, 6 s / 11 s / 30 s / 99 s for 4 / 8 / 16 / 32 states); see
  [`experiments/E9-proof-feasibility.md`](experiments/E9-proof-feasibility.md). The stubs were not the chip's engine, so
  they have been removed from `formal/` and nothing in section 9.4 relies on them; `formal/engine` does the same job on
  the real `engine_slice`.

* **Level 3 slice: a UART TX program proof works on the real RTL** (**proved**). `programs/uart_tx.sm` is compiled by
  `sw/compiler/smc.py` (with graph checks) and proved against a wire-level spec monitor for every byte sequence and tick
  pattern; mutation and cover checks confirm it is not vacuous. Frame-long properties need strengthening
  invariants tied to the monitor position; these are now **generated automatically** from the compiled table
  (`sw/compiler/invgen.py`). Branching, data-dependent programs (I2C, CAN) are the next open case.
  See the second half of [`experiments/E9-proof-feasibility.md`](experiments/E9-proof-feasibility.md).
* **SPI master (mode 0) is proved too** (**proved**), with the same generated-invariant flow and an independent pin-level
  monitor (MSB first, MOSI stable across every rising edge, the received byte equals the MISO values actually seen).
  Nine mutants are all rejected (run by hand). UART needs 4 states and SPI 6, so 32 states per engine is likely oversized (E1/E2).
* **I2C master write (data-dependent control flow) is proved** (**proved**). The invariant generator now forks on the ACK bit and
  emits per-path invariants tied to the monitor's own record of the sampled bit. Both paths are covered, twelve mutants
  are rejected, and mutation testing exposed a spec gap (a monitor must require that results are delivered, not only check
  them when they are). I2C needs 11 states / 40-bit words. See the I2C section of
  [`experiments/E9-proof-feasibility.md`](experiments/E9-proof-feasibility.md).
* **First stream blocks for CAN and USB low-speed** (`src/`, plain readable Verilog, checks in `formal/blocks/`):
  bit stuffer/destuffer (one shared `stuff_tracker`; CAN limit 5 both values, USB limit 6 ones only), NRZI
  encoder/decoder, bit-serial CRC. **Proved** by induction: the wire never carries a run longer than the limit, tx to rx
  round trip returns exactly the data with no error, the destuffer flags a stuffing violation on exactly the right
  steps, NRZI decode(encode(x)) = x. The CRC is only **tested** (BMC against the published check values for
  CRC-15/CAN, CRC-5/USB, CRC-16/USB), not proved. Seven block mutants are rejected. `tx_pipeline` / `rx_pipeline` chain
  CRC, stuffing and NRZI behind one small interface (the program sends a RAW / DATA / CRC / STUFF bit and branches on
  `stuff_due`). **Bounded** exhaustive check (BMC, every data stream): an 11-bit USB frame with CRC-5 and a 12-bit CAN frame
  with CRC-15 come back as the same data, no stuffing error, good CRC residue. The pipeline is now wired into the
  engine as four block ops (`send_raw`, `send_data`, `send_crc`, `send_stuff`) plus a `stuff_due` condition; the host byte
  stream is continuous (the shifter refills itself from the host FIFO, so there are no gaps between bytes), and `c0 = N`
  now loads any value 0..15 (word width 41 to 45 bits: a cost to review in E1). **USB low-speed token transmitter**
  (`programs/usb_ls_token_tx.sm`, 15 states) runs on the real engine RTL; its line levels are compared
  bit-for-bit (SYNC, PID, address/endpoint, CRC-5, stuff bits, NRZI, 8-tick bit times) with an independent Python model
  (`sw/model/usb_token.py`) for six tokens (**tested**). This is not an all-data proof (the branch on `stuff_due`
  depends on the data, so the path-enumerating invariant generator does not apply; an unbounded proof needs counter-based
  invariants, future work). Missing on the transmit side: EOP.
  **Receive side** (engine ops `recv_raw`, `recv_data`, `rx_start`, `push_status`; conditions `in_low`, `in_high`): the input pin
  goes through NRZI decode, stuff-bit removal and a CRC check (`rx_pipeline`); in a receive state `c0--` counts only real data
  bits, and an optional per-engine resync re-aligns the sampling point on every input edge. Programs: `usb_ls_token_rx.sm`
  (11 states), `can_frame_rx.sm` (fixed one-byte data frames, 15 states). **Tested** end to end in the cocotb suite against the
  Python models `sw/model/usb_token.py` and `sw/model/can_frame.py` (stuffed frames, a 6 % fast sender, a corrupted CRC).
  **CAN transmit** (`programs/can_frame_tx.sm`, 21 states, so the chip now has 32 states per engine: 48-bit words, about
  11,000 generic cells in Yosys, up from 7,000: a cost to review in E1/E2): arbitration on SOF, ID and RTR (sent, then
  sampled; a mismatch releases the bus), CRC and stuff bits from the pipeline, then CRC delimiter, ACK slot (checked),
  ACK delimiter and EOF by pin actions, and a result code pushed to the host (0 acknowledged, 1 no ACK, 2 lost arbitration;
  new block op `push_c0`). **Tested** in the cocotb suite on a wired-AND bus model against `can_frame.py`.
  **Second counter, second input, flags, runtime CRC** (all **tested** in the cocotb suite): a second 4-bit counter `c1` (`c1 = N`,
  `c1 = rx` to take a length just received, `c1 = sh` to take a length the host just sent, `c1--`, `c1++`, condition
  `c1_zero`) makes CAN data length variable: `can_frame_rx_var.sm` and `can_frame_tx.sm` handle 0..8 data bytes (the table
  word is now 51 bits, the host stages it in 7 bytes). A second input pin per engine (`PIN_IN2`, conditions `se0`,
  `in2_low`, `in2_high`) lets `usb_ls_token_rx_eop.sm` wait for the USB end of packet. An engine can read another engine's
  output pin on P5..P10 inside the chip (a shared flag; `flag_watch.sm`). The CRC (width up to 16, polynomial, start value,
  residue, inverted or not) is set per engine through registers 0x18..0x1F, resetting to CAN-15 on even engines and USB-5 on
  odd ones. The stuffing rule (run length, either value or ones only) is register 0x20 with the same kind of reset values, so
  any engine can run any of the bit-stuffed protocols. IRQ_LEVEL (0x21) sets how many received bytes raise the interrupt. A receive FIFO that fills up now sets a sticky overflow bit in
  FIFO_STATUS (the FIFOs are 8 bytes deep, so a host must read while a long frame arrives). The chip is about 13,000 generic
  cells in Yosys with two engines; four engines (`N` in `src/project.v`) would be about 26,000, so two is the default until
  the hardening run says what fits. The `formal/` jobs pass with the runtime CRC. **Receive path** (**proved**, `formal/rx_engine`): for any program table, any settings and any input, the byte,
  stuff error, CRC, every byte pushed to the host and the data-bit count in `c0` match a reference receiver written from
  the protocol rules (k-induction, 4-state table). **CAN receiver** (**proved**, `formal/can_rx`): `can_frame_rx_var.sm` delivers bytes after data
  bits 8, 16, 19 and every 8 up to 19 + 8*DLC, then takes 15 CRC bits and delivers the status, for any waveform, tick
  pattern and DLC. **CAN transmitter**
  (**proved**, `formal/can_tx`): every bit from start of frame to the last CRC bit is the host's bytes, the right CRC-15 or a stuff bit sent
  exactly when due; the engine gives up arbitration only when the bus differs; the result byte matches what happened; for any
  bytes, bus waveform, tick pattern and length. **USB token receivers** (**proved**, `formal/usb_rx`) and **any-table engine proof** (**proved**, `formal/engine`):
  see section 9.4. Not yet done: error frames, real area and timing from the hardening run.

Optimization techniques to apply:

* **Area**: palette indirection for pin actions; single shared table write port;
  per-engine private blocks only where concurrency requires; narrow counters;
  avoid barrel shifters (shifts are serial); reuse the arc comparator.
* **Timing**: registered state word; shallow arc priority logic (3 arcs, 4-bit
  condition select); registered pin outputs; synchronizers on every input.
* **Power**: tick-gated engines (idle engines do not toggle); disabled engines
  hold state.
* **Proof-driven**: every simplification must keep P9 (equivalence to the golden
  model) green; the golden model stays simple and unoptimized forever.

## 12. Area budget

**As built** (the table is the early estimate): about **13,000 generic cells** in Yosys with two engines. In the hardening
run on commit `ef7188e` the layout was about 39 % full and passed DRC, LVS and antenna checks, but **setup timing failed**
in the slow corner by 2.6 ns. Since then the pulse-width timer and the protocol detector were added: Yosys counts
21,126 generic cells, estimated at 57 % of the core ([autodetect.md](docs/autodetect.md), section 11).

Available: ~32K cells nominal; plan for **<= 65 % utilization** (~20K cells).
All numbers are *(est.)* and are overwritten after E0/E7.

| Block | Estimate (cells) | Notes |
|-------|------------------|-------|
| 4 engine controls (tick gen, state/dwell/arc logic, counters, config) | ~5,000 | ~1.2K each |
| Table memory 4 x 32 x 48 b = 6 Kb | ~9,000 as flops; less as latches; macro is separate area | **The main risk (E1)** |
| Stream blocks (shifter, coder, stuffer, resync, arb, CRC) | ~4,000 | E4 decides sharing |
| TX/RX FIFOs (2-deep, 16 b) | ~1,200 | E3 |
| Pin matrix | ~1,000 | E5 |
| Host SPI + registers + CDC | ~1,500 | |
| **Total with flop table** | **~22,000** | **Over budget by design; E1/E2/E3 exist to fix this** |

Cut order if over budget: states per engine (32 -> 24), engine count (4 -> 3),
counter widths, FIFO depth, then blocks together with the protocols that need
them (Ethernet first, then USB, then CAN). Never cut the proofs.

If there is room: deeper FIFOs, a fifth engine, a second CRC unit.

## 13. Software stack

**As built:** `sw/compiler/` (compiler, invariant generator, image builder, presets), `sw/host/` (MicroPython library and
board setup), `sw/ui/` (web page), `sw/model/` (Python models of CAN, USB tokens and the detector, not of the whole
engine) and `sw/tests/`. There is no `sw/check/` and there is no `spec/` folder.

| Piece | Description |
|-------|-------------|
| `sw/compiler/` | `.sm` -> table words, palette, config registers; emits hex/mem/C header; runs the graph checks (9.3). Clear errors with line numbers |
| `sw/check/` | Program-level checker: reachability, totality, deadlock/livelock analysis, resource limits; also generates the SymbiYosys harness from `.spec` |
| `sw/model/` | **Cycle-accurate Python reference model** of the engine and blocks. Mirrors the golden RTL model; used in lockstep tests |
| `sw/host/` | MicroPython loader and driver for the RP2350: `load(table)`, `configure(engine, ...)`, `write(bytes)`, `read(n)`, `status()` |
| `programs/` | `.sm` + `.spec` for each protocol in section 10, plus the invented demo protocol |
| `spec/` | Protocol specs (monitors) and independent peer models used by tests |

The model and compiler come first (Phase 1) so the architecture is validated on
real programs before any large RTL exists.

## 14. Repo layout

```
.
├── README.md            # this document
├── info.yaml            # Tiny Tapeout config (8x4 tiles)
├── src/                 # Verilog; the top is project.v
├── formal/              # one folder per proof job, each with run.sh
├── test/                # cocotb tests
├── sw/                  # compiler, host library, web page, models, their tests
├── programs/            # .sm state tables
├── experiments/         # proof feasibility write-up
└── docs/                # datasheet, overview, verification, detector design, bring-up, AI usage
```

## 15. Schedule and phase gates

**This is the plan as first drawn**, not a record of progress.

Today is 2026-12-19; the deadline is 2027-01-18 (**30 days**). Target: submit
by **Jan 16**, two days of buffer.

```mermaid
gantt
    dateFormat  YYYY-MM-DD
    title Protocol emulator plan
    section Phase 0 - Foundations and experiments
    Template, CI, empty design through the flow    :p0a, 2026-12-19, 3d
    E0 E1 E6 E9 stubs and proof feasibility         :p0b, after p0a, 4d
    section Phase 1 - Spec and vertical slice
    Golden model, table format, compiler            :p1a, 2026-12-22, 5d
    One engine, UART TX, proved end to end          :p1b, after p1a, 3d
    Freeze architecture v1                          :milestone, p1m, 2026-12-30, 0d
    section Phase 2 - Core protocols
    Full engine, blocks, host SPI                   :p2a, 2026-12-30, 5d
    SPI and I2C tables, program proofs              :p2b, after p2a, 4d
    section Phase 3 - Scale
    Multi-engine, pin matrix, shared flags          :p3a, 2027-01-04, 4d
    CAN and USB-LS, block proofs                    :p3b, after p3a, 4d
    section Phase 4 - Close out
    Full flow at 8x4, fix timing and congestion     :p4a, 2027-01-09, 4d
    GLS, equivalence, coverage, mutation testing    :p4b, 2027-01-09, 5d
    Stretch protocols (Ethernet, sniffer)           :p4c, 2027-01-11, 3d
    Docs, write-up, submission                      :p4d, 2027-01-13, 4d
```

Phase gates (nothing moves on until the gate is green):

* **P0**: an empty 8x4 design passes the full flow and CI. E0, E1, E6 and E9
  numbers recorded. E9 confirms proofs are feasible; if not, the engine is
  simplified now.
* **P1**: the **vertical slice**: one engine running a UART TX table, with P1-P3
  and P9 proved on the RTL, the UART program proof passing, and the Python
  model in lockstep. Architecture v1 frozen. Section 12 rewritten with measured numbers.
* **P2**: UART, SPI (all modes) and I2C tables each pass program proofs and
  peer-model simulations; host can load and run over the real SPI link in
  simulation.
* **P3**: concurrency proofs and tests pass (full-duplex UART; SPI + I2C
  simultaneously); block proofs complete; CAN and USB-LS demonstrated; timing
  closes in the real flow.
* **P4**: gate-level sims and netlist equivalence pass, coverage/mutation
  targets met, docs and trust map complete, GDS and precheck green.

## 16. Risks

| Risk | Likelihood | Impact | Mitigation |
|------|------------|--------|------------|
| Table memory too large for the area | High | High | E1 first; palette trick; latch or macro; fewer states per engine; engine count 3 |
| Proofs too slow or do not converge | Medium | High | E9 in week 1; small engine; golden model stays simple; time-boxed CI; fall back to bounded proofs with documented depth |
| 60 MHz timing not met | Medium | High | Registered state word; E6; 3-clock minimum state time fallback |
| SRAM macro or latch table fails precheck | Medium | Medium | Flops are the safe baseline; adopt others only after a clean precheck |
| GitHub Actions flow > 6 h | Low-Med | Medium | Local hardening via the custom GDS action |
| Architecture too weak for CAN/USB | Medium | Medium | Vertical slice and Phase 1 programs test it early; cut those protocols, not the proofs |
| 30-day schedule | High | High | Hard gates; stretch protocols cut first; buffer days; vertical slice before breadth |
| Over-claiming | Medium | High | The trust map in 9.4 states exactly what is proven vs tested |
| No silicon to measure pad speed | Certain | Low | Conservative timing; document assumptions |

## 17. Open questions

**Answered since:** 2 engines of 32 states (1); flip-flops (2); dedicated host pins (4). The rest is as written.

1. Engine count (3/4/5) and states per engine. *(E2)*
2. Table memory implementation: flops, latches, or SRAM macro; word width. *(E1)*
3. Do we need target-mode features in hardware (I2C clock stretching, address
   match), or are conditions on watched pins plus a counter enough? *(Phase 1)*
4. Host link on dedicated pins or shared with `uio`. *(E5)*
5. Proof strategy per property: full k-induction vs bounded depth, and which
   solvers. *(E9)*
6. Is the minimum state time 2 clocks or 3? *(E6)*
7. Which stretch protocol first: Ethernet or an invented demo protocol?

## 18. Submission checklist

The list as first drawn; its boxes are not kept up to date. The current state is at the top of this page.

- [ ] Public repo with RTL, tests, `info.yaml` set to 8x4
- [ ] Tiny Tapeout flow and precheck green on the latest template/action
- [ ] Gate-level simulation passing; netlist equivalence passing
- [ ] Engine proofs (P1-P10) and block proofs green in CI
- [ ] Program proofs for UART, SPI, I2C (+ CAN, USB-LS if delivered)
- [ ] Architecture and table-format documentation
- [ ] Compiler, checker and example programs with specs
- [ ] Host loader/driver for the demo board (written; not tried on a board)
- [ ] Verification write-up: trust map, coverage, mutation score, AI usage
- [ ] Final submission form filled before **2027-01-18 23:59 AoE**
