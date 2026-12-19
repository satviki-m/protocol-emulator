# Protocol Emulator ASIC

A reprogrammable, multi-engine protocol emulator for the
[Jane Street ASIC competition](https://blog.janestreet.com/protocol-emulator-asic-competition/)
(IHP 130 nm CMOS5L via Tiny Tapeout, 8x4 tiles, deadline **2027-01-18 23:59 AoE**).

> **Status: design phase.** This README is the implementation roadmap and the
> living design spec. No RTL yet. Everything marked *(est.)* is an estimate
> that Phase 0 must replace with synthesis numbers. Everything marked *(open)*
> is a decision that an experiment in section 9 will close.

---

## Table of contents

1. [Goals and how we are judged](#1-goals-and-how-we-are-judged)
2. [Hard constraints](#2-hard-constraints)
3. [Architecture overview](#3-architecture-overview)
4. [Engine microarchitecture](#4-engine-microarchitecture)
5. [Instruction set (draft v0)](#5-instruction-set-draft-v0)
6. [Timing model](#6-timing-model)
7. [Host interface, memory map, pins](#7-host-interface-memory-map-pins)
8. [Differentiators](#8-differentiators)
9. [Optimization plan (done *before* implementation)](#9-optimization-plan-done-before-implementation)
10. [Area budget](#10-area-budget)
11. [Software stack](#11-software-stack)
12. [Verification plan](#12-verification-plan)
13. [Repo layout](#13-repo-layout)
14. [Schedule](#14-schedule)
15. [Risks](#15-risks)
16. [Open questions](#16-open-questions)
17. [Submission checklist](#17-submission-checklist)

---

## 1. Goals and how we are judged

The organizers say flexibility is the main criterion: *can the chip be
reprogrammed to speak a protocol it was not designed for?* After that: which
protocols are demonstrated, what is unique about the architecture, how it was
designed and verified, and how good the write-up is. A smaller feature set with
a strong architecture and verification story is explicitly competitive.

| Tier | Goal | Why |
|------|------|-----|
| **Must** | UART, SPI (modes 0-3), I2C (100/400 kHz) as *assembly programs* on a generic core, with assembler, host loader, tests | The baseline of the challenge |
| **Must** | Clean Tiny Tapeout flow + precheck at 8x4, gate-level sim passing, written architecture/ISA/verification docs | Submission requirements |
| **Should** | Multiple concurrent engines (full-duplex UART, SPI + I2C at once), controller *and* target roles | Called out as a plus |
| **Should** | Hardware assists that make USB-LS and 10BASE-T feasible: line coders, bit-stuffing, CRC, edge resync | "The more protocol work the chip does itself, the better" |
| **Stretch** | Low-speed USB and 10 Mbit Ethernet demos; logic-analyzer/sniffer mode | Stretch goals / reverse-engineering use case |
| **Stretch** | Other protocols: 1-Wire, JTAG/SWD, PS/2, CAN | Show of flexibility |

Guiding principle: **a PIO-class core, done well, plus a few cheap hardware
assists, with a verification story better than anyone else's.** We do not build
a fixed UART/SPI/I2C block anywhere.

## 2. Hard constraints

| Item | Value | Source / note |
|------|-------|---------------|
| Process | IHP 130 nm CMOS5L (sg13g2), 1.2 V | Tiny Tapeout IHP Verilog template, `main` branch |
| Area | 8x4 tiles = 32 tiles, ~202 x 155 um each, ~1.0 mm2 nominal | Organizers suggest ~1K logic cells per tile (~32K cells) |
| Pins | 8 in (`ui_in`), 8 out (`uo_out`), 8 bidir (`uio`) + `clk`, `rst_n` | No analog pads; 3.3 V I/O on the board, 1.2 V core |
| Clock | 60 MHz from RP2350 (confirmed OK), +/- crystal error (~92 ppm measured on one board) | No PLL assumed; optional external oscillator |
| Pad/mux delay | ~10 ns round trip, ~66 MHz max output (estimates, no silicon yet) | I/O at full 60 MHz is the ceiling |
| State | Lost when deselected; flops are not zero at power-up | Need reset path and fast program reload |
| Flow | Tiny Tapeout RTL-to-GDS + precheck; local hardening allowed only via the custom GDS action (6 h CI limit) | Do not use our own flow |
| Submission | Public repo: RTL, tests, passing GDS/precheck, ISA docs, assembler + examples, verification write-up (incl. AI usage) | |

## 3. Architecture overview

N identical, deterministic **protocol engines** (default N=4, *open*) share one
host interface, one instruction memory, and a pin matrix. Each engine runs a
tiny program at one instruction per *tick*, where a tick is a programmable
divide of the 60 MHz clock. Cross-engine flags let engines cooperate.

```mermaid
flowchart LR
    subgraph HOST["Demo board: RP2350 (MicroPython)"]
        H1["loader.py<br/>assembler output .hex"]
        H2["driver API<br/>send/recv bytes"]
    end

    subgraph CHIP["ASIC (8x4 tiles)"]
        SPIS["Host SPI slave<br/>(CDC synchronizers)"]
        REGS["Register file / memory map<br/>config, status, FIFO access"]
        IMEM["Instruction memory<br/>128 x 16b (open: flops/latch/SRAM)"]
        subgraph ENG["Engines 0..N-1"]
            E0["Engine 0"]
            E1["Engine 1"]
            E2["Engine 2"]
            E3["Engine 3"]
        end
        FLAGS["Shared IRQ/sync flags (8)"]
        PINMUX["Pin matrix<br/>per-engine OUT/SET/SIDE/IN groups,<br/>OE control, priority resolve"]
    end

    PADS["24 digital pins<br/>(ui_in / uo_out / uio)"]

    H1 -- "program words" --> SPIS
    H2 -- "TX/RX bytes, status" --> SPIS
    SPIS <--> REGS
    REGS -- "write port" --> IMEM
    REGS <-- "TX/RX FIFOs, config" --> ENG
    IMEM -- "fetch ports" --> ENG
    ENG <--> FLAGS
    ENG -- "pin out/oe/in" --> PINMUX
    PINMUX <--> PADS
    REGS -- "irq to host" --> SPIS
```

Design choices already made (with rationale):

* **Parallel engines, not a barrel processor.** 10BASE-T needs a pin edge every
  3 clocks (20 MHz half-bit rate); a 4-way barrel at 60 MHz gives each engine
  15 MIPS, which kills the stretch goals. Parallel engines are also easier to
  reason about and verify.
* **PIO-style ISA, not a general CPU.** No ALU, no multiplier, no caches. Pin
  I/O, shifting, counting, and timing are first-class instructions.
* **Delay baked into instructions + per-engine clock divider.** Removes NOPs and
  makes slow protocols cost the same program size as fast ones.
* **Everything parameterized** (engine count, IMEM depth, FIFO depth, shift
  widths) so the area experiments in section 9 are parameter sweeps, not rewrites.

## 4. Engine microarchitecture

```mermaid
flowchart TB
    subgraph TICK["Tick generator"]
        DIV["Clock divider<br/>12.4 fixed-point<br/>(per engine)"]
        DLY["Delay counter<br/>(5 b, from instruction)"]
    end

    IMEMP["IMEM read port"] --> IR["Instruction register<br/>+ decoder"]
    PC["PC (7 b)<br/>wrap top/bottom regs"] --> IMEMP
    IR --> PC

    subgraph DP["Datapath"]
        X["X (16 b)"]
        Y["Y (16 b)"]
        OSR["OSR 16 b<br/>shift dir, autopull thr."]
        ISR["ISR 16 b<br/>shift dir, autopush thr."]
        CNT["Shift counters"]
        CRC["CRC/LFSR unit<br/>(programmable poly)"]
        COND["Condition logic<br/>X==0, Y==0, X!=Y, pin, OSR empty"]
    end

    TXF["TX FIFO<br/>(host to engine)"] --> OSR
    ISR --> RXF["RX FIFO<br/>(engine to host)"]
    OSR --> LC
    CRC <--> OSR
    CRC <--> ISR

    subgraph IO["Pin side"]
        LC["Line coder<br/>none / NRZI / Manchester /<br/>bit-stuff + NRZI"]
        SS["Side-set + SET pins<br/>+ OE (direction)"]
        SMP["Input sampler<br/>2-FF sync + edge detect<br/>+ phase resync"]
    end

    LC --> SS
    SS --> POUT["to pin matrix"]
    PIN["from pin matrix"] --> SMP
    SMP --> ISR
    SMP --> COND
    SMP -- "edge resets divider phase" --> DIV
    COND --> PC
    DIV -- "tick" --> IR
    IR --> DLY
    DLY -- "stall" --> IR
    FLG["Shared IRQ flags"] <--> IR
```

Execution model:

1. On every **tick**, if not stalled (delay, blocking `WAIT`/`PULL`/`PUSH`/`IRQ`),
   the engine executes the instruction at PC, then loads the delay counter with
   the instruction's delay field.
2. `WAIT` on a pin edge optionally **re-aligns the divider phase** (clock
   recovery for free; see section 8).
3. Side-set pins change in the same tick as the instruction, so SPI SCLK
   toggling costs no extra instructions.
4. Reset puts PC at `wrap_bottom`, empties FIFOs, drives all OEs low (inputs).
   Reset is the only initialization; nothing relies on power-up values.

## 5. Instruction set (draft v0)

16-bit instructions: `[15:13] opcode | [12:8] delay/side-set | [7:0] operands`.
The 5-bit field is split between `delay` and `side-set` per program
(`.side_set N` takes N bits from the top of the field, as in PIO).

| Op | Mnemonic | Operands | Purpose |
|----|----------|----------|---------|
| 000 | `JMP` | cond(3), addr(5) | Jump within the current 32-word page. Conditions: always, `!X`, `X--`, `!Y`, `Y--`, `X!=Y`, `PIN`, `!OSRE` |
| 001 | `WAIT` | pol(1), src(2), idx(3), resync(1) | Stall until pin/IRQ flag matches; optional divider re-alignment on the edge |
| 010 | `IN` | src(3), count(5) | Shift bits from pins/X/Y/null/ISR into ISR (autopush) |
| 011 | `OUT` | dst(3), count(5) | Shift bits from OSR to pins/X/Y/PC/ISR/exec (autopull) |
| 100 | `PUSH`/`PULL` | dir, iffull/ifempty, block | FIFO transfer |
| 101 | `MOV` | dst(3), op(2), src(3) | Move with none/invert/reverse. Sources/dests include `CRC` and `TIMER` |
| 110 | `IRQ` | clear, wait, idx(3) | Set/clear/wait on shared flags |
| 111 | `SET` | dst(3), imm(5) | Immediate to pins / pindirs (OE) / X / Y |

Notes:

* IMEM is **128 words = 4 pages of 32**. `JMP` stays inside the page (5-bit
  address); a far jump is `MOV PC, X`. Typical programs fit in one page: UART
  ~6 instructions, SPI ~6, I2C master ~25. *(open: confirm with real programs
  in Phase 1; widening to 18-bit instructions is the fallback)*
* Config registers (not in the instruction stream): pin bases/counts for
  IN/OUT/SET/side-set, wrap top/bottom, shift directions, autopush/pull
  thresholds, clock divider, line-coder mode, CRC polynomial/init/width.
* A minimal program (UART 8N1 TX, one bit = 8 ticks):

```asm
.program uart_tx
.side_set 1 opt
    pull block        side 1 [7]   ; line high = stop bit (8 ticks), then wait for a byte
    set  x, 7         side 0 [7]   ; start bit, 8 ticks
bit:
    out  pins, 1                   ; data bit (1 tick)...
    jmp  x--, bit            [6]   ; ...+ 1 + 6 delay = 8 ticks per bit
    ; falls through to the top: the next `pull ... side 1` is the stop bit
```

(Illustrative; it is validated against the reference model in Phase 1.)

Exact encodings are frozen at the end of Phase 1 (section 14), after the
protocol programs have been written against the draft.

## 6. Timing model

`bit period = (divider) x (ticks per bit)`, with the instruction delay field
giving the ticks per bit. At 60 MHz:

| Protocol | Rate | Divider (clocks/tick) | Ticks/bit | Result |
|----------|------|-----------------------|-----------|--------|
| UART | 115200 | 65 | 8 | 115385 baud (+0.16 %) |
| UART | 9600 | 782 (needs 12-bit divider) | 8 | 9591 baud |
| SPI | 1 MHz | 15 | 4 | exact |
| SPI | ~15 MHz | 1 | 2 | limited by pads (~66 MHz max output) |
| I2C | 100 kHz | 60 | 10 per SCL period | exact |
| I2C | 400 kHz | 15 | 10 per SCL period | exact |
| USB low-speed | 1.5 Mbit/s | 5 | 8 | exact; RX uses edge resync |
| 10BASE-T | 10 Mbit/s | 3 | 2 (Manchester half-bits) | exact; needs the Manchester coder |

The 12.4 fixed-point divider exists so unusual baud rates stay within ~0.1 %.
The divider is the reason the 5-bit delay field is enough.

## 7. Host interface, memory map, pins

### Pin map (draft)

| Pin group | Use |
|-----------|-----|
| `ui_in[0]` | Host SCK |
| `ui_in[1]` | Host CS_n |
| `ui_in[2]` | Host MOSI |
| `uo_out[0]` | Host MISO |
| `uo_out[1]` | Host IRQ (FIFO ready / flag) |
| `ui_in[7:3]`, `uo_out[7:2]`, `uio[7:0]` | **19 protocol pins**, assignable to engines via the pin matrix |

Open-drain/tri-state protocols (I2C, 1-Wire, SPI MISO) must use `uio`; the
pin matrix supports per-pin OE. *(open: whether the host link can instead share
`uio` to free 5 pins, e.g. when the board's MCU also needs those pins.)*

### Host SPI protocol

Mode 0, 16-bit address+command frame followed by data. Host SCK is **never used
as a clock inside the chip**: SCK/CS/MOSI go through 2-FF synchronizers into the
60 MHz domain and are edge-detected (keeps STA simple, avoids CDC hacks in the
Tiny Tapeout flow). Host SCK limit is therefore ~15 MHz.

### Memory map (draft)

| Range | Contents |
|-------|----------|
| `0x000-0x07F` | IMEM write (128 x 16 b), read-back for debug |
| `0x100 + 0x40*n` | Engine n: config (pins, wrap, shift, divider, coder, CRC), control (enable/restart/step), status (PC, FIFO levels, stall reason) |
| `0x1xx` | Engine n TX FIFO write, RX FIFO read |
| `0x200` | Shared IRQ flags, global enable, chip ID/version register |

Programs reload in well under a millisecond (128 words x 16 bit over SPI), which
makes the "state lost on deselect" constraint a non-issue.

## 8. Differentiators

Each is chosen because it is **cheap in area** and **unlocks a protocol or a
use case** the plain PIO model cannot do in software at 60 MHz. Each has its
own area experiment (E4-E6) and a cut line if it does not fit.

| Feature | Cost (est.) | Unlocks |
|---------|-------------|---------|
| **Line coders** (NRZI, Manchester, bit-stuff) on the OUT path | ~150 cells/engine | USB-LS TX, 10BASE-T TX in a few instructions |
| **Programmable CRC/LFSR** (width up to 32, poly/init configurable), fed by OUT/IN bit stream | ~250 cells (shared or per engine) | USB CRC5/16, Ethernet CRC32, 1-Wire CRC8, CAN CRC15 |
| **Edge resync** (`WAIT ... resync`) | ~50 cells/engine | Clock recovery for USB-LS/Ethernet RX, UART RX re-sync |
| **Cycle timer** (`MOV x, TIMER`) + `IN` capture | ~100 cells | Logic-analyzer / sniffer / protocol timing measurement programs |
| **Shared IRQ flags** | ~50 cells | Cross-engine handshakes, full-duplex coordination, bus-listener + responder pairs |
| **Single-step / breakpoint debug** via host | ~100 cells | Debuggability; helps verification and the demo |

Story for the write-up: the engine is a generic bit-banger; the *assists* are
the minimal set of transforms (coding, CRC, alignment) that high-rate link-layer
protocols need, all optional per program.

## 9. Optimization plan (done before implementation)

"Optimization first" means: spend the first week deciding the architecture
with data. Each experiment below has a measurable gate. Experiments use a
**stub design** (parameterized RTL skeletons, not the final RTL), run through
Yosys synthesis and, where needed, the real Tiny Tapeout/LibreLane flow.

| ID | Question | Method | Gate / decision rule |
|----|----------|--------|----------------------|
| **E0** | What do things actually cost in sg13g2? | Synthesize an empty template, a 16-bit register, 32:1 mux, 16-bit counter, 4-deep FIFO; read cell areas from the liberty file | Replace every *(est.)* in section 10 with numbers |
| **E1** | IMEM implementation: flops vs latches vs IHP SRAM macro | Synthesize 128x16 as (a) flops + mux, (b) latch array with write-enable gating, (c) SRAM macro (Ken Pettit's CMOS5L walkthrough); compare area, timing, power-grid/precheck effort | Pick the smallest option that passes precheck. Latches must pass STA with clock-gating checks; macros must pass the power-stripe/precheck steps. If a macro frees > 2K cells it is worth the integration risk, else flops |
| **E2** | Engine count and IMEM sharing (A: 4 engines + shared 128-word IMEM, 4 read ports; B: 4 private 32-word banks; C: 2 engines + larger IMEM) | Parameter sweep on the stub; compare area and the program-size evidence from Phase 1 | Choose the max engine count that fits at <= 65 % utilization after E1 |
| **E3** | Datapath widths: OSR/ISR 16 vs 32, X/Y 8 vs 16, FIFO depth 2 vs 4, divider width | Sweep; check against the protocol programs (UART/SPI/I2C need 8 bit; USB/Ethernet are word-oriented but can stream) | Smallest widths that still run all Must/Should programs without extra instructions |
| **E4** | Line coders: shared vs per engine | Estimate usage per protocol; area for 1 shared + arbitration vs per-engine | Per engine if < 2 % of total area, else shared on 1-2 engines |
| **E5** | CRC unit: per engine vs shared, max width | Area vs programs that need it (USB, Ethernet) | Shared if arbitration is simpler than area saved |
| **E6** | Pin matrix topology: full crossbar vs grouped (base+count windows) | Area and timing of mux trees for 19 pins x N engines | Choose grouped windows unless a demo protocol needs arbitrary pin mapping |
| **E7** | Timing: critical path (IMEM read -> decode -> condition -> PC) at 60 MHz | Run OpenSTA on the stub through the full flow with the default SDC | Slack >= 10 % at 60 MHz. If not: register the IMEM output (adds 1 fetch stage, handled with prefetch on branch-not-taken) |
| **E8** | Routability/utilization | Full Tiny Tapeout flow at 8x4 with the stub | Utilization <= 65 %, no congestion failure, hold fixed by the flow; this is the real budget |
| **E9** | Power-up and deselect behavior | Gate-level sim with X-propagation from power-up | Every flop reaches a known value via `rst_n` alone |

Optimization techniques to apply (checked in the stub and again in the final design):

* **Area**: share one IMEM write port; encode FSM states one-hot only where it
  shortens the critical path; avoid wide barrel shifters (shift-by-count is a
  1-bit-per-tick serial shifter, plus `OUT`/`IN` up to 16 bits via a short
  sequencer rather than a barrel); share a single comparator for `X!=Y`
  and CRC compare.
* **Timing**: keep the instruction decode shallow (the 3-bit opcode and fixed
  fields mean a 2-level decode); register pin outputs for glitch-free,
  jitter-free edges; synchronizers on every input.
* **Power**: gate engine ticks with the divider enable (no free-running
  dynamic activity in idle engines); disabled engines hold state.
* **Verification-driven optimization**: every simplification must keep the
  Python reference model and RTL bit-exact (section 12).

## 10. Area budget

Total available: ~32K cells nominal; plan for **<= 65 % utilization** (~20K
cells) to leave room for clock tree, buffers, hold fixes, and routing.
All numbers are *(est.)* and are overwritten after E0/E8.

| Block | Estimate (cells) | Notes |
|-------|------------------|-------|
| 4 engines (datapath + control + divider + config) | ~10,000 (2.5K each) | ~200 flops each |
| IMEM 128 x 16 | ~4,000 as flops (less as latches/SRAM) | E1 |
| TX/RX FIFOs (2-4 deep, 16 b) | ~2,500 | E3 |
| Pin matrix | ~1,000 | E6 |
| Host SPI + register file + CDC | ~1,500 | |
| CRC + line coders + timer | ~1,000 | E4/E5 |
| **Total** | **~20,000** | At the limit; E1-E3 sweeps are expected to free room |

If the total exceeds the budget, cut in this order: FIFO depth, X/Y width,
engine count 4 -> 3, line coders from engines 2-3, CRC width.
If there is a lot of room left, use it for: a second CRC unit, deeper FIFOs,
more IMEM, a 5th engine.

## 11. Software stack

| Piece | Description |
|-------|-------------|
| `sw/asm/` | Python assembler (`.asm` -> `.hex`/`.mem`/C header), PIO-like syntax with `.program`, `.side_set`, `.wrap`, labels, defines; error messages with line numbers; round-trip disassembler |
| `sw/model/` | **Cycle-accurate Python reference model** of the engine. Golden source of truth for RTL tests |
| `sw/host/` | MicroPython loader and driver for the RP2350 on the TT demo board: `load(program)`, `configure(engine, ...)`, `write(bytes)`, `read(n)` |
| `programs/` | Example programs: `uart_tx`, `uart_rx`, `spi_master` (modes 0-3), `spi_slave`, `i2c_master`, `i2c_slave`, then stretch: `usb_ls_tx/rx`, `eth10_tx`, `onewire`, `jtag`, `ps2`, `sniffer` |

The reference model is built **first** (Phase 1) so the ISA is validated against
real protocol programs before any Verilog exists.

## 12. Verification plan

Verification is a scoring criterion, so it is a first-class deliverable.

| Layer | Tool | What |
|-------|------|------|
| Reference model vs RTL | cocotb + Python model | Lockstep, bit-exact comparison of PC, registers, pin outputs per tick on random programs |
| Instruction-level | cocotb, constrained-random | Random legal programs, random FIFO/pin stimulus; coverage of every opcode x operand x stall condition |
| Protocol-level | cocotb protocol models (UART, SPI, I2C, USB-LS, Ethernet) | The emulator talks to an independent model of the *peer*; both controller and target roles |
| Assembler | pytest | Encode/decode round trips, error cases, fuzzing against the disassembler |
| Formal | SymbiYosys | Properties: PC stays in range, FIFOs never over/underflow, no X after reset, divider never drops ticks, OE/pin matrix has no multi-driver conflict |
| Gate-level | cocotb on the post-PnR netlist | Same protocol tests on the synthesized netlist with SDF where practical, X-propagation from power-up |
| Hardware-in-loop (optional) | FPGA (if available), then silicon demo | Same `programs/` and host driver |
| CI | GitHub Actions | Lint (Verilator), unit tests, assembler tests, then the Tiny Tapeout GDS workflow on every push |

AI-assisted work (spec drafting, test generation, review) will be logged in
`docs/ai-usage.md` as the competition asks.

## 13. Repo layout

```
.
├── README.md              # this roadmap/spec
├── info.yaml              # Tiny Tapeout config (tile size 8x4)
├── src/                   # RTL (Verilog; top is tt_um_*)
│   ├── project.v          # top: host IF + engines + pin matrix
│   ├── engine.v
│   ├── fetch_imem.v       # wrapper over the E1 winner
│   ├── fifo.v
│   ├── crc_unit.v
│   ├── line_coder.v
│   ├── pin_matrix.v
│   ├── host_spi.v
│   └── config.json        # LibreLane/TT hardening config
├── test/                  # cocotb tests + Makefile (RTL and GL)
├── sw/
│   ├── asm/               # assembler + disassembler
│   ├── model/             # reference model
│   └── host/              # MicroPython driver
├── programs/              # example protocol programs
├── experiments/           # E0-E9 stub designs and results (kept for the write-up)
└── docs/
    ├── isa.md             # frozen ISA spec (generated from the source of truth)
    ├── verification.md
    ├── ai-usage.md
    └── results.md         # area/timing/power numbers, demo captures
```

## 14. Schedule

Today is 2026-12-19; the deadline is 2027-01-18, so there are **30 days**.
We aim to submit by **Jan 16**, leaving a two-day buffer.

```mermaid
gantt
    dateFormat  YYYY-MM-DD
    title Protocol emulator plan
    section Phase 0 - Foundations and experiments
    Template, CI, empty design through the flow   :p0a, 2026-12-19, 3d
    E0 cell costs, E1 IMEM, E7 timing stub        :p0b, after p0a, 4d
    section Phase 1 - Spec and model
    Reference model + assembler + UART/SPI/I2C programs :p1a, 2026-12-22, 7d
    Freeze ISA v1, decide E2/E3/E6                 :milestone, p1m, 2026-12-29, 0d
    section Phase 2 - Core RTL
    Engine, FIFO, host SPI, single-engine UART     :p2a, 2026-12-29, 6d
    SPI and I2C on one engine, lockstep tests      :p2b, after p2a, 4d
    section Phase 3 - Scale
    Multi-engine, pin matrix, shared flags         :p3a, 2027-01-04, 5d
    Line coders, CRC, resync                        :p3b, after p3a, 4d
    section Phase 4 - Close out
    Full flow at 8x4, fix timing/congestion         :p4a, 2027-01-09, 4d
    GLS, formal, coverage closure                   :p4b, 2027-01-09, 5d
    Stretch demos (USB-LS / Ethernet / sniffer)     :p4c, 2027-01-12, 3d
    Docs, write-up, submission                      :p4d, 2027-01-13, 4d
```

Phase gates (nothing moves on until its gate passes):

* **P0**: an empty `8x4` design passes the full flow and CI; E0/E1/E7 numbers
  recorded in `experiments/`.
* **P1**: UART, SPI (all modes), and I2C programs run correctly in the Python
  model; ISA v1 frozen; the area budget in section 10 is rewritten with real numbers.
* **P2**: single-engine RTL runs the three programs bit-exactly against the model;
  host can load and run a UART program over the real SPI link in simulation.
* **P3**: multi-engine concurrency tests pass (UART full duplex; SPI + I2C
  simultaneously); the design closes timing at 60 MHz in the real flow.
* **P4**: gate-level sims pass, formal properties proven, docs complete, GDS
  and precheck are green.

## 15. Risks

| Risk | Likelihood | Impact | Mitigation |
|------|------------|--------|------------|
| Area over budget / routing congestion | High | High | Parameterized design, E0-E3/E8 early, utilization target 65 %, cut list in section 10 |
| 60 MHz timing not met | Medium | High | Shallow decode, E7 first; pipeline IMEM output as fallback |
| SRAM macro / latch IMEM fails precheck | Medium | Medium | Flops are the safe baseline; only adopt macro/latch after a clean precheck |
| GitHub Actions flow > 6 h | Low-Med | Medium | Local hardening via the custom GDS action; keep the design small |
| ISA too tight (program size, delay field) | Medium | Medium | Write all Must programs against the draft before freezing; 18-bit fallback |
| Schedule slip (30 days) | High | High | Fixed gates, stretch goals cut first, buffer days, simplest working core first |
| Verification debt | Medium | High | Model-first development; lockstep tests from the first RTL commit |
| No silicon to test I/O speed/jitter | Certain | Low | Conservative timing, simulate pad delays, document assumptions |

## 16. Open questions

1. Engine count (3/4/5) and IMEM sharing scheme. *(E2)*
2. IMEM style: flops, latches, or SRAM macro. *(E1)*
3. Instruction width: stay at 16 bits or move to 18 for far jumps and wider
   delay. *(Phase 1 program-size evidence)*
4. Is the host link on dedicated pins or shared with `uio`? *(E6/pin budget)*
5. Do we need target-mode features (clock stretching, address match) in
   hardware, or is `WAIT` + IRQ enough? *(Phase 1: I2C target program)*
6. Should the first stretch demo be USB-LS or 10BASE-T? (Both need the line
   coders and CRC; USB needs RX resync, Ethernet needs tighter clock accuracy.)

## 17. Submission checklist

- [ ] Public repo with RTL, tests, `info.yaml` set to 8x4
- [ ] Tiny Tapeout flow + precheck green on the latest template/action
- [ ] Gate-level simulation passing
- [ ] ISA and architecture documentation
- [ ] Assembler + example programs for UART, SPI, I2C (+ stretch protocols)
- [ ] Host loader/driver for the demo board
- [ ] Verification write-up (including formal and AI usage)
- [ ] Final submission form filled before **2027-01-18 23:59 AoE**
