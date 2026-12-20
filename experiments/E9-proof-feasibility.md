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
