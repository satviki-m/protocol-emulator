# How the entry measures up to the judging criteria

Written 2026-12-22 against `phase0` at `33a90e0`, with this branch (latch tables, readback, virtual pins) not yet merged.
Source for the criteria: the [competition announcement](https://blog.janestreet.com/protocol-emulator-asic-competition/),
read the same day. The final submission form is not published yet; look again nearer the deadline
(2027-01-18, 23:59 AoE).

## What the page says

> "There's no fixed weighting. Flexibility is the main thing: can the chip be reprogrammed to support protocols it wasn't
> designed for?"

Also judged: "which protocols you demonstrate, anything unique your architecture makes possible, and how you designed and
verified it." "A design with fewer protocols but a strong architecture and verification approach can definitely be
competitive." "We'll also weigh your write-up heavily, how easy it is to read, and how clearly it explains any new
techniques or flows you introduce."

Required to submit: a public repository with RTL, tests and a passing GDS and precheck from the Tiny Tapeout flow;
architecture and ISA documents; a toolchain with example programs; a verification write-up; a note on AI use.
Gate-level simulation is strongly recommended. Required protocols to start: UART, SPI, I2C. Stretch: low-speed USB,
10 Mbit Ethernet. About four designs are taped out, "the most novel".

## Criterion by criterion

| Criterion | Where we stand | Verdict |
|---|---|---|
| Flexibility | Tables loaded over SPI, any table; 38 programs; bit stuffing, NRZI, CRC up to 16 bits and pin routing all set at run time | Good design, **evidence is weak**: nothing shows a protocol that was chosen after the hardware was frozen |
| Protocols demonstrated | UART, SPI mode 0, I2C master, CAN, USB low-speed pieces, 1-Wire, PS/2, JTAG, SWD and many more | Broad; thin in places: SPI modes 1 to 3, SPI chip select, I2C target, a full USB exchange, Ethernet |
| Unique | On-chip protocol detector with a proved transmit gate; engine proved for any table | Strong, but the detector apart from its gate has two directed tests and no proof |
| Design and verification | Golden-model proof of the engine, program proofs for more than half the programs, mutants, random whole-chip test | The strongest part |
| Write-up | README of about 11,600 words that is still the original plan with "As built" notes; good short `docs/overview.md` and `docs/verification.md` | **Weakest part relative to its weight** |
| Sign-off | Last run with timing read missed 60 MHz by 2.6 ns; the current design has never been hardened | **Blocking** |

## Biggest gaps

1. **No passing GDS of the present design.** Without it there is no entry. Precheck and gate-level test last passed at
   `b4e4820`, before the pulse timer and the detector. CI results after that were not visible from this session.
2. **60 MHz is unproven, and the detector is the likely worst path.** In the estimate below the whole chip's longest path
   starts and ends in the detector (19.6 ns in the crude model, engines about 13 ns).
3. **Flexibility is asserted more than shown.** Judges cannot tell a general machine from one shaped around its own list of
   programs.
4. **The write-up is hard to read.** A judge meets a plan from before the code, with corrections in place.
5. **The documents lag the tree.** On `phase0`, `docs/verification.md` says no test of the detector RTL is in the
   repository, but `test/test_detect.py` has two, and it counts 17 proved programs of 35 where the tree now has more of both. `docs/info.md` still allows SCK at a quarter of the chip clock, while
   `verification.md` says reads then come back one bit late.
6. **Nothing has met a real device.** No FPGA run; every peer model was written inside the project.
7. **Hard limits a judge may probe:** 32 states (`i2c_master` uses all of them; whole SWD transfers need about 49), two
   engines, three outputs and two inputs per engine, no complemented output for differential USB.

## Ranked improvements

Effort: S = one short session, M = a long session or two, L = several. Risk is the risk of breaking something or of not
getting there.

| # | Improvement | Why | Effort | Risk |
|---|---|---|---|---|
| 1 | Harden the current tree in CI (gds, precheck, gate-level test) and read the timing report | Gap 1. Everything about area and speed below is an estimate until then | S to start, hours of CI per run | finding failures late is the risk of not doing it |
| 2 | Timing cut T1 in the detector (below) | Takes the detector off the top of the path list | S | low, one-clock difference from the model at most |
| 3 | Merge the latch tables (`explore/MERGE-PLAN.md`) | About 117,000 um2 back, roughly 12 % of the die; room for routing and timing fixes | S to M: two conflicts now, `formal/host/regs_proof.v` and `test/chip_model.py` | medium: latches through hardening are untried here |
| 4 | Rewrite the README as a short judge's document (what it is, block diagram, table format, three demos, what is proved, limits); move the plan to `docs/history.md` | Write-up is weighed heavily | M | low |
| 5 | Flexibility demonstration: pick three protocols after the RTL freeze (one made up by someone else), write the tables, test them against independent peers, record what each needed and what did not fit | Gap 3; the main criterion | M | low; a failure is also worth reporting |
| 6 | FPGA run of UART, SPI, I2C and the detector against real devices | Gap 6; the page suggests it. `fpga.yaml` exists but is switched off | M, needs the owner's board | medium |
| 7 | SPI modes 1 to 3 and an I2C target program, each with a test | Fills the required three; no RTL change expected | S each | low for SPI; I2C address match may have to go through the host |
| 8 | Detector: simulation that compares the RTL with `sw/model/autodetect.py` in CI, plus proofs of the loader (writes only while the engine is off) and of the report registers | The most novel block is the least checked | M | low |
| 9 | Refresh `verification.md`, `info.md`, `overview.md` after each merge | Gap 5 | S | none |
| 10 | A per-pin invert bit in the pin matrix, so one engine gives D+ and D- | Makes USB low-speed real; a general feature | S, plus proof and test updates | low to medium; SE0 still needs a second signal |
| 11 | 64-state tables, paid for by the latch saving | Removes the limit a judge is most likely to hit | L: word format, compiler, proofs, host | high this late; only after 1 to 3 are green |

Not worth it: 10BASE-T (6 clocks a bit is too few for the engine; it would need its own serialiser and a CRC-32) and an
SRAM macro (REPORT.md section 10).

Order: 1 and 2 first, then 3, then 1 again. Run 4, 5 and 7 beside them, since they do not touch `src/`.

## Detector: area and timing cuts

Measured with `explore/measure.py` (yosys onto assumed cell areas and delays): good for comparing variants, **not** for
claiming area or timing. **No cut below has been simulated or proved.**

Today: `autodetect` alone 6,057 cells, 514 flip-flops, 74,560 um2, 19.3 ns; `detect_measure` is 54,431 um2 of it. The
whole chip is 21,168 cells, 399,426 um2, 19.6 ns.

### Timing

| Cut | Change | Effect | Cost |
|---|---|---|---|
| **T1** | In `detect_measure.v`, `counting`, `unit_done` and `strobe` compare with `unit_r` (the stored unit) instead of `unit1` (the unit being computed in this clock) | detector 19.3 to **14.6 ns**, whole chip 19.6 to **14.8 ns**, 236 cells smaller | differs only in the clock of an edge, where the counter is 0 or 1; `unit1` matters there only for a bit time of a few clocks. The Python model should be changed the same way and compared |
| T2 | In `off`, use `unit_r >> 2` instead of `unit_meas >> 2` | shortens the remaining path (measure the pulse, then judge it) | the off-grid test lags one refinement; not measured |
| T3 | If CI still reports the detector: classify a pulse one clock after its edge (register `width` and `sub`, then round and compare) | cuts the path roughly in half | about 40 flip-flops and a change to the model; not measured |

The path left after T1 is still in the detector: `unit - sub`, rounding, `off_grid`. At 14.6 ns in this model there is no
safe margin to 16.7 ns once the wires are real, so the gds report decides about T2 and T3.

**T1 is done** on the branch that adds `formal/detect_timing` (see there). The version in the code keeps one more
term than the trial above, so that it is exact: `counting = unit_r != SAT || (learn && wa < unit_r) || restart`.
Proved equal to the old logic in every clock, except when eight-pulse averaging makes or unmakes a unit of about
17 ms; no model change is needed. The random chip test passes (53 sessions, detector included). Estimated path:
detector 19.3 to 15.4 ns, whole chip with latch tables 15.1 ns. Still to do: the gds timing report.

### Area

| Cut | Saves (um2 / FF) | What is lost |
|---|---|---|
| A3: data-change counters 8 to 4 bits | 2,600 / 16 | little: only "any" and "which is larger" are used, though saturation at 15 can flip a close comparison |
| A1: frame trials for 7 to 10 bits only, not 12 | 2,800 / 18 | a longer frame can no longer outvote a 10-bit one, so some traffic reported unknown today could be taken for 8N1 |
| A2: no NEC and 1-Wire leader detection | 2,400 / 9 | two feature bits; the detector loads no receiver for either |
| A4: no transmit gate counting | 2,050 / 6 | automatic sending, and with it the proved gate. **Not recommended** |
| A6: measurement timers 18 bits | 5,600 / 19 | longest measurable pulse 4.4 ms: the NEC leader (8 to 10 ms) goes |
| A6: measurement timers 16 bits | 10,200 / 35 | longest pulse 1.1 ms: NEC goes, and silence, pause and slow-UART limits all move |
| Drop the detector | about 75,000 | the most unusual feature of the entry |

The savings do not add exactly. A prescaler (count every second or fourth clock while keeping 16 or 18 bits) would keep
the long times at the cost of bit-time accuracy at high rates; it was not measured.

**Advice:** take T1. Take A3 if area is short. Leave the rest: merging the latch tables saves more than every detector
area cut together and costs no feature.

## Not checked

CI results, the gds timing report and whether the repository is public (all needed before submission); the behaviour of
every cut above; anything on an FPGA or silicon.
