# E9: proof feasibility (stub engine)

**Question.** Can we prove, for *every possible table*, that an optimized engine
implementation equals a simple golden model, within CI time?

**Setup** (`formal/e9/`)
- `engine_ref.v`: golden model. Binary state, table read combinationally, down-counting dwell.
- `engine_opt.v`: optimized structure. One-hot state, registered state word, up-counting dwell.
- `miter.v`: the table is `(* anyconst *)` (one arbitrary constant table), ext/cond inputs, tick and reset are free.
  Asserts equal state, pins and counter, plus three inductive-strengthening invariants.
- Stub contents: 3 arcs/state, 16 conditions, a 4-bit counter, 5-bit dwell, ~48-bit words. No stream blocks, one engine.
- Tools: YoWASP Yosys 0.72 + SymbiYosys, `smtbmc` with z3 (the slowest common solver), k-induction (unbounded proof), depth 8.
  Run: `formal/e9/run_e9.sh` (see "Local setup").

**Results** (wall clock, one laptop, includes tool start-up)

| States | Table bits | Result | Time |
|--------|-----------|--------|------|
| 4  | ~200  | PASS (k-induction, unbounded) | 6 s |
| 8  | ~420  | PASS | 11 s |
| 16 | ~900  | PASS | 30 s |
| 32 | ~1,900| PASS | 99 s |

Growth is roughly 2-3x per doubling of table size. Extrapolating, a 64-state engine is about 5 minutes with z3,
and boolector/bitwuzla/abc-pdr (available in CI via the OSS CAD Suite image) are typically much faster.

**Mutation check.** Changing the dwell comparison in `engine_opt.v` (`up != dwell` to `up < dwell - 1`) makes both
the base case and the induction step fail on the equivalence assertion, so the proof is not vacuous.

**Findings that change the spec**
1. **Naive formulation does not scale.** The first attempt (table as a free input per cycle plus a "table is stable"
   assumption, depth 30) did not finish in 10 minutes even for 4 states. Using one `anyconst` table and a short
   depth fixed it. Proof style is a design decision, recorded here.
2. **Induction needs invariants.** Equivalence alone did not close; we had to add
   `registered_word == table[state]`, one-hot, and `dwell_ref + up_opt == dwell_field`. Expect one or two such
   invariants per block. Budget time for them.
3. **Table stability is a real precondition (P8).** The optimized engine caches the state word, so it is only
   equal to the golden model if the table does not change while running. Hardware must enforce "table writes only
   while the engine is disabled".
4. **Self-arc semantics.** A self-arc currently *re-enters* the state and re-applies entry actions (needed by the
   UART DATA loop's `c0--`), so a wait state with a counter action would act on every re-evaluation. Decide whether
   to add an explicit "stay" arc type. (Open question for Phase 1.)

**Verdict for the E9 gate.** Control-path equivalence for any table is feasible at the planned size (32 states).
Not yet tested: stream blocks (CRC, stuffer, coder), multiple engines sharing flags, program-level proofs on a fixed
table, and solver time with the real (wider) state word.

## Local setup (Windows, no Docker)

```
python -m venv venv-formal
venv-formal/Scripts/pip install yowasp-yosys z3-solver
```
SymbiYosys expects `yosys`, `yosys-smtbmc` and `yosys-witness` on PATH. YoWASP names them `yowasp-*`, so add three
one-line `.cmd` shims (`yosys.cmd` -> `yowasp-yosys %*`, etc.) and put `venv-formal/bin` (for `z3.exe`) on PATH.
`abc pdr` is not available this way (no `yosys-abc`); the CI image or Docker has it.

---

# Level 3 slice: UART TX program proof on the RTL

Files: `programs/uart_tx.sm`, `sw/compiler/smc.py`, `formal/uart_tx/` (`engine_slice.v`, `uart_tx_proof.v`, `run.sh`).

**What is proved.** The UART 8N1 TX table, compiled from `uart_tx.sm`, is run on the real slice-engine RTL
(table fixed as constants, host FIFO and tick pattern free) against a wire-level spec monitor, for every byte
sequence and every tick pattern, by unbounded k-induction (depth 8 base case):
- after a byte is taken, the line is low for 8 ticks, then the 8 data bits LSB first (8 ticks each), then high for 8 ticks;
- outside a frame the line is high;
- the engine only takes a byte that was offered, and never starts a frame inside a frame.

The compiler also runs graph checks (totality, targets exist, reachability) before anything is loaded.

**Result.** PASS, induction closes in under a second. Cover check reaches a complete 0xA5 frame at step 81, so the
proof is not vacuous.

**Mutation check** (each planted bug must stop the proof from passing):

| Mutation | Result |
|----------|--------|
| START dwell 7 to 6 (short start bit) | FAIL, counterexample |
| default arc IDLE condition swapped | FAIL, counterexample |
| STOP dwell 7 to 6 (short stop bit) | not proved (induction step fails) |
| shifter sends MSB first | not proved (induction step fails) |

The last two show "unknown" rather than a concrete trace because the bug only shows 80+ ticks into a frame,
beyond the depth-8 base case. Either way the proof does not pass.

**Findings**
1. **Frame-long properties need strengthening invariants that tie engine state to the monitor position**
   (state, `c0`, shifter contents and dwell counter as functions of the tick count `k`). Without them the
   first attempt (depth 40, no invariants) ran past 4 minutes in the base case alone. With them the proof closes
   instantly. Writing these by hand per protocol will not scale to I2C or CAN.
   **Implication for the plan:** generate the invariants automatically from the compiled table (each state
   plus its dwell implies a bound on its counters), or prove frame properties as bounded checks plus per-state
   local properties. This is the main open problem for Level 3.
2. The proof is in **tick time**. Mapping ticks to clock time depends on the tick generator (P4), which is proved
   separately.
3. The compiler and engine already agree on a word layout; that layout needs a single source of truth
   (generated header) before the real RTL exists.

---

# Level 3 follow-up: generated invariants

`sw/compiler/invgen.py` removes the hand-written strengthening invariants. It simulates the compiled table on a
canonical run (a byte always offered, a tick every step) and, for every tick `k` since a byte was taken, emits
`state`, `c0`, dwell counter and shifter contents as a Verilog `case (k)` of assertions
(`formal/uart_tx/invariants.vh`, generated by `run.sh`). The UART proof now closes with **no hand-written
invariants** (induction successful, under a second; cover still reaches a full frame at step 81).

**Why this is sound.** Generated invariants are only lemmas for the induction. They are asserted and proved like any
other property, so a wrong one makes the proof fail, never pass. The spec monitor stays hand-written and independent
of the program, so a buggy program yields self-consistent invariants but still fails the spec assertions.

**Mutation check, full pipeline** (compile, generate invariants, prove, per mutant):

| Mutation | Result |
|----------|--------|
| START dwell 7 to 6 | FAIL |
| STOP dwell 7 to 6 | FAIL (previously only "not proved"; the generated invariants make the base case concrete) |
| default arc of IDLE swapped | FAIL |
| shifter sends MSB first (RTL bug) | not proved (induction step fails against the generated `sh` invariant) |
| one generated invariant deliberately corrupted | not proved |

**Limits (be explicit in the write-up).**
1. Assumes control flow does not depend on data (true for UART TX). Programs whose arcs depend on data bits
   (I2C ACK handling, CAN arbitration) have several canonical traces; the generator must enumerate the data-dependent
   branches (finite, since conditions come from a small set) and emit a disjunction per `k`. Not implemented yet.
2. Assumes one frame is the unit of progress and the engine is back at idle between frames.
3. Only covers the transmit direction. Receive programs have the environment driving the pin, so the canonical run
   needs a pin-stimulus model.
4. The generator reimplements the engine semantics in Python; that copy must stay equal to the RTL. The Python
   reference model planned in `sw/model/` should become the single source for both.

**Next:** extend the generator to branching traces (a first target is the SPI controller, which is data-independent
in control flow but has more parameters than UART), then I2C master for the data-dependent case.

---

# Level 3: SPI controller (mode 0)

Files: `programs/spi_master_mode0.sm`, `formal/spi_master/` (`spi_proof.v`, `run.sh`), shared engine `formal/common/engine_slice.v`.

The slice engine and compiler were extended for this (three output pins `line`/`sck`/`cs`, a MISO input, an 8-bit RX
shifter, `shift_out_msb`, `sample`, `push`). The UART proof was re-run on the extended engine and still passes.

**What is proved** (every byte sequence, every MISO behaviour, every tick pattern; unbounded k-induction, base depth 8):
- CS_n is low for exactly the 72 ticks around a frame and high otherwise; SCK idles low;
- SCK rises exactly 8 times, each high phase 4 ticks; MOSI carries the byte MSB first, is stable across every
  rising edge and changes only while SCK is low;
- the byte handed to the host (once per frame, at the end of the last high phase) equals the 8 MISO values actually
  present at the rising edges, first sample = MSB;
- the engine only takes a byte it was offered and never starts a frame inside a frame.

The monitor is written from the SPI mode-0 definition and observes the **pins** (it captures MISO at each observed
SCK rising edge itself), not the engine's internal receive register, so it is independent of the program.

**Result.** PASS (induction closes in under a second). Cover check reaches a full frame (byte 0xA5, MISO high,
`rx = 0xFF`) at step 69.

**Mutation check** (compile, generate invariants, prove; none may pass):

| Mutation | Result |
|----------|--------|
| High phase 3 ticks instead of 4 | FAIL |
| Sample MISO on the falling edge (CPHA=1 style) | FAIL |
| Never sample MISO | not proved |
| CS released one phase early | not proved |
| MOSI changes while SCK is high | FAIL |
| LSB first instead of MSB first | FAIL |
| RX shift register order bug (RTL) | not proved |
| Program never finishes (`on never`) | rejected by `invgen.py` (no frame end) |
| One generated invariant corrupted | not proved |

**Findings**
1. The generator needed one extension for SPI: the monitor-side bookkeeping flag `pushed` is also an induction
   invariant (`pushed == (k >= push_k)`), so it is generated too. The monitor interface contract (names `byte_q`,
   `rxm_eff`, `pushed`, `k`, `active`) is now a documented part of the toolchain.
2. The generator handled SPI without further changes because its control flow is data independent, as UART's is.
   The data-dependent case (I2C ACK/NACK, CAN arbitration) is still unsolved.
3. The compiler grew to ~6 states with 16 control bits per word (37-bit words for ABITS=3); this is the first real
   data point for the table-memory sizing in README section 12 (see below).

**Table size data point.** UART: 4 states x 34 bits. SPI mode 0: 6 states x 37 bits. Both fit in 8 states, well under
the planned 32 states per engine, which supports shrinking the per-engine table (E1/E2).

---

# Level 3: I2C master (data-dependent control flow)

Files: `programs/i2c_master_write1.sm`, `formal/i2c_master/` (`i2c_proof.v`, `run.sh`), generator `sw/compiler/invgen.py`
(now branching), shared engine `formal/common/engine_slice.v`.

**Program.** START, one byte MSB first, 9th clock with SDA released, sample the ACK bit, then branch on it:
ACK goes through `OK`, `GAP` (an extra state that makes the two paths differ in length), NACK goes through `ERR`;
both push the result and send STOP. 11 states, 40-bit words (ABITS=4). SDA/SCL are open drain (`1` = released).
The engine gained one condition (`rx_lsb`, the last sampled input bit) and now takes its reset pin values from state 0.

**What is proved** (every byte, every target behaviour inside the ACK slot, every tick pattern; unbounded k-induction,
base depth 8): START is SCL high with SDA falling; 8 data bits MSB first with SDA stable while SCL is high; the
9th clock with SDA released; then, depending on the ACK bit the target actually gave at the SCL rising edge, the exact
STOP waveform (ACK frame = 92 ticks, NACK frame = 88 ticks); the byte handed to the host equals the last 8 bits seen on
the bus and bit 0 equals the ACK/NACK given; one push per frame, and a push always happens (completeness);
the bus is released when idle. The monitor observes the pins and records the sampled SDA bits itself.
Assumed environment: the target only pulls SDA low inside the ACK slot; no clock stretching.

**Result.** PASS, induction closes in about 2 s. Cover reaches both paths (NACK at step 89, ACK at step 93).
UART and SPI proofs re-verified after every generator/engine change.

**Generator changes (branching).** `invgen.py` now forks on data-dependent conditions, collects every complete path
(here 2), and emits per tick the disjunction over live paths. Three further relations had to be generated, each found
from a counterexample to induction:
1. a path that took a decision carries `smp_eff[s-1] == V && rx_o[0] == V`, tying the engine's branch to the
   independent monitor's record of the s-th sampled bit (keeps the two paths apart);
2. the engine's last sample equals the monitor's record from the moment it is taken (`rx_o[0] == smp_eff[m-1]`);
3. with `--count-rises`: the monitor's rising-edge counter `nrise_eff` as a function of `k`, and that a rising edge
   can only be seen at entries where the program raised SCL.
The monitor interface contract (names the proof file must provide) is documented at the top of `invgen.py`.

**Mutation check** (compile, generate invariants, prove; none may pass):

| Mutation | Induction proof | Deep bounded check, constrained inputs |
|----------|-----------------|----------------------------------------|
| ACK/NACK branch inverted | not proved | FAIL |
| NACK path also takes the GAP state (wrong length) | not proved | FAIL |
| GAP dwell 3 to 2 | FAIL | n/a |
| master drives SDA low in the ACK slot (forces an ACK) | not proved | FAIL |
| no START (SDA never falls) | FAIL | n/a |
| no STOP (SDA never rises) | not proved | FAIL |
| SDA changes while SCL is high | FAIL | n/a |
| LSB first | FAIL | n/a |
| NACK path does not push the result | not proved | FAIL (after the completeness fix below) |
| ACK sampled in the SCL-low phase | not proved | FAIL |
| RX register order bug (RTL) | not proved | n/a |
| one generated invariant corrupted | not proved | n/a |

"Not proved" means the induction step does not close; the deep bounded check (100 ticks, ticks every cycle, byte 0xA5,
free target) turns it into a concrete failing trace, and the unmutated design passes the same check.

**A spec gap found by mutation.** The "NACK does not push" mutant first *passed* the deep check: the monitor only checked
the pushed byte *if* a push happened and never required one. Added a completeness assertion (once the frame is past the
push point, `pushed` must be set) to the I2C monitor, and the same for SPI. This is the main lesson for the write-up:
mutation testing audits the spec monitors, not just the programs.

**Limits.** No clock stretching, no repeated START, one byte, write only, single master (no arbitration), target model
only drives SDA in the ACK slot. Arbitration (CAN, I2C multi-master) adds a second data-dependent condition (drive versus
sample mismatch) that forks the same way and should fit the generator; read transfers need the target to drive data
bits, so the environment model grows. The generated invariants still assume the host offers a byte before each frame.
