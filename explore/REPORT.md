# Exploration report: optimizations, features and design variants

Nothing in `src/`, `formal/`, `test/`, `programs/`, `sw/` or `docs/` was changed. Every experiment is in `explore/`.

## How the numbers were made, and how far to trust them

* Yosys 0.72 (yowasp), mapped onto [`cells.lib`](cells.lib): a stand-in for sg13g2 whose cell areas are **approximate
  (recalled, no PDK here)**. `measure.py` reports cells, flip-flops, latches, area and a longest path from a simple
  linear delay model (also assumed). No placement, routing, clock tree or hold fixing.
* Calibration against the one finished gds run (run 7, commit `ef7188e`): real area about 39 % of ~1.0 mm2, so **real is
  about 1.16 x the areas here**; real slow-corner path 16.6 + 2.61 = 19.2 ns against 13.2 ns here, so **real is about
  1.45 x the delays here**. One data point each. Use them to compare variants; only a CI gds run settles timing.

## Summary and recommendation

In order of value:

| # | Do | Effect | Effort and risk |
|---|---|---|---|
| 1 | Read a gds run of the current tree | settles whether timing still needs work | none |
| 2 | **Latch state tables** (section 1) | -36 % of the design | small proof done; needs a gds and gate-level run |
| 3 | Loopback self-test script and test (section 5) | silicon bring-up and storage check, 0 cells | hours |
| 4 | Ship the capture program (section 6) | logic-analyzer mode, 0 cells | a cocotb test |
| 5 | State/counter readback and virtual pins (sections 7, 4) | debug and pad-free flags, about 900 um2 | small |
| 6 | Register `crc_ok` when adding the new conditions (section 8) | avoids about +2 ns | trivial |
| 7 | If timing misses: `block_both`, then `lateselect` (section 3) | about -2 to -3 ns | engine proofs stand |
| 8 | Extra 16-state engines (section 2) | 3 or 4 channels | after 2 and a decision on the detector |

Not recommended: narrower words, 64 states, latch FIFOs, a two-phase engine, a separate table readback multiplexer.

Already known from the verification session and not repeated here: `byte_fifo` `full` is wrong after the pointers wrap.

## 1. Table storage

The state tables are most of the chip: 110,000 of 144,000 um2 in one engine block, 69 % of the whole design
(yosys gives each flip-flop bit a feedback multiplexer for its write enable).

| Variant (`storage.sh`) | Cells | Flip-flops | Latches | Area um2 | Path ns |
|---|---:|---:|---:|---:|---:|
| table 32 x 51, flip-flops (today) | 3,322 | 1,632 | 0 | 110,000 | 1.9 |
| table 32 x 51, latches | 1,709 | 32 | 1,632 | 46,400 | 1.3 |
| whole chip, today | 16,330 | 3,918 | 0 | 316,400 | 10.1 |
| whole chip, latch tables | 12,080 | 974 | 3,008 | 204,000 | 10.2 |
| whole chip, latch tables and latch FIFOs | 11,441 | 770 | 3,264 | 194,200 | 9.8 |

**Latch tables save about 112,000 um2 (36 % of the design), about 11 points of the die after scaling.** The variant
([`variants/table_mem_latch.v`](variants/table_mem_latch.v)) has the same ports as `src/table_mem.v`. Each word's gate
comes straight from a flip-flop, and the data is the host's staging register, which is not written again until a later SPI
transfer.

* **Verification cost: small.** `variants/table_latch.sh` proves it equal to a flip-flop table (induction **PASS**, cover
  **PASS**, a broken version **rejected**; 4 words x 3 bits, the structure repeats per word and bit). The engine proofs
  take the table as a free input, so **none of them change**.
* **Risks, not measured:** (a) the flow must accept latches: instantiate `sg13g2_dlhq_1` explicitly (with a behavioural
  model for RTL simulation) rather than rely on inference; (b) STA will time paths through an open latch (staging
  register to engine logic), which are false because the engine is in reset while written; (c) gate-level simulation and
  precheck have to be run. **First step: one CI gds run with only this change.**
* Not worth it: latch FIFOs save 10,000 um2 more but put latches on a path used while running, and need their own proof.
  A 4-byte FIFO saves 3,000 um2 each but halves the host's reaction time.

### Depth: 16, 32 or 64 states

| One engine block | Area, flip-flop table | Area, latch table |
|---|---:|---:|
| 16 states (48-bit word) | 83,200 | 55,700 |
| 32 states (51-bit, today) | 143,700 | 85,100 |
| 64 states (54-bit) | 272,800 | 148,500 |

State counts of the 26 programs in `programs/`: 19 need 16 or fewer, 6 need 17 to 31, one (`i2c_master`) needs exactly 32.
So keep 32 for the first two engines. 64 costs more than a third engine and nothing needs it. **Engines of different
depth** are the useful variant: a 16-state third engine runs 19 of the 26 programs (UART, SPI, I2C write, CAN receive, USB
token receive) for about two thirds of a full engine.

### Narrower words: not worth it

* The 4 condition bits of the default arc are ignored by the engine and synthesis already removes their storage
  (1,504 latches per 32 x 51 table, not 1,632).
* Dropping the second conditional arc saves 9 bits (18 %), but 8 programs use it (in 8 states of `can_frame_tx`, already 31
  states), so they would need more states than 32.
* "Default = self or next state" covers about three quarters of states, not all (`can_frame_tx` has 12 other targets).
* A per-engine action palette (4-bit index for pins, block op and counter ops) saves about 160 bits net per engine, but
  `i2c_master` and `usb_ls_packet_tx` use 17 distinct actions, one more than 4 bits hold.
* A second read port shared between engines, or one table for two engines, does not reduce storage and costs a 2-clock
  minimum state time and new proofs.

## 2. Third and fourth engine

Whole chip (`engines.sh`; `N` and `AB` changed in a copy of `project.v`). "Die" is area x 1.16 over ~1.0 mm2 (estimate).

| Engines x states | Flip-flop tables um2 | Die | Latch tables um2 | Die |
|---|---:|---:|---:|---:|
| 2 x 16 | 196,100 | 23 % | 143,200 | 17 % |
| **2 x 32 (today)** | 316,400 | 37 % | 204,000 | 24 % |
| 3 x 16 | 297,800 | 34 % | 218,900 | 25 % |
| 3 x 32 | 475,600 | 55 % | 307,000 | 36 % |
| 4 x 16 | 383,600 | 44 % | 278,100 | 32 % |
| 4 x 32 | 621,800 | 72 % | 396,800 | 46 % |

Not measured, added up from the rows above and the one-engine table: two 32-state engines plus one 16-state engine is
about 265,000 um2 with latches (31 %); plus two 16-state engines about 325,000 um2 (38 %).

* With flip-flops, 3 full engines (55 %) fit the README's 65 % ceiling only without the on-chip detector. The unfinished
  detector RTL was reported at about 7,900 more cells (handover note, not re-measured), very roughly 150,000 um2 (17 %).
* With latches, **2 x 32 + detector is about 41 %, and 2 x 32 + 2 x 16 + detector about 55 %**.
* Path length does not grow with the engine count in synthesis (engines do not share logic on the long path). Routing
  and the host read multiplexer do grow; only a gds run shows that.
* Verification cost of more engines: the engine proofs are per `engine_slice` and hold for every copy. A 16-state engine
  needs the proof run at `ABITS=4` as well, and the compiler and host tools must know each engine's depth. Pin matrix and
  host registers have no proofs today, so more engines add only test work there.

Recommendation: **keep 2 engines until a gds run confirms latches**; then add two 16-state engines if the detector is
dropped or comes in small, one if not. Four concurrent channels is a strong demonstration for little proof work.

## 3. Critical path

The longest path today starts at the TX FIFO pointers and runs: `tx_empty` -> condition select -> next state -> table
read -> block-op decode -> RX FIFO write (or CRC). One engine block, 32 states (`timing.sh`):

| Variant | Behaviour | Engine block um2 | Path ns | Scaled to real (x1.45) | Verification |
|---|---|---:|---:|---:|---|
| today | | 143,700 | 10.4 | ~15.0 (limit 16.6) | |
| `onehot`: decode arc targets before the priority select | same | 145,800 | 9.4 | ~13.7 | `equiv.sh`: **equivalent** |
| `lateselect`: read three words, choose last | same | 171,000 | 8.1 | ~11.7 | `equiv.sh`: **equivalent** |
| `block_txreg`: `tx_valid` from a flip-flop | a byte is seen 1 clock later | 143,600 | 9.3 | ~13.5 | engine proofs unchanged (only `engine_block`) |
| `block_rxreg`: RX FIFO written 1 clock later | same for the host | 144,000 | 9.2 | ~13.3 | engine proofs unchanged |
| `block_both`: the two above | | 144,000 | 9.0 | ~13.0 | engine proofs unchanged |
| `block_both` + `onehot` | | 146,800 | 10.5 | ~15.2 | |
| `block_both` + `lateselect` | | 171,100 | 8.7 | ~12.6 | |
| `twophase`: block ops one clock after entering a state | **different**, 2-clock minimum | 144,400 | 6.6 | ~9.6 | golden model and every program proof must be redone |

**Read the path column as +-1 ns.** ABC's mapping changes with unrelated edits (`block_both` + `onehot` comes out worse
than `block_both` alone), so differences under about 1 ns are not evidence. Measured area of a "same behaviour" variant
is reliable; its speed gain is not, except `lateselect` and `twophase`.

Recommendation:

1. **Get the gds numbers for the current tree first.** The estimate (about 15.0 ns against 16.6) says the earlier fixes
   probably closed timing, with too little margin to be sure.
2. If it misses or the margin is thin: **`block_both`** first (two flip-flops, no engine change, so the engine proofs
   stand; `formal/` job for FIFOs or host, if merged, needs a look).
3. Then `lateselect` (+27,000 um2 per engine, proved equivalent). With latch tables it is easily affordable.
4. Do not do `twophase`: it buys the most and costs the proofs.

`equiv.sh` was checked against a deliberately broken variant, which it does not prove.

## 4. Chaining between engines

| Idea | Cost | Verification | Recommendation |
|---|---|---|---|
| An engine reads another's output on P5..P10 (exists today, `flag_watch.sm`) | 0 | tested | use it; costs a pad |
| **Virtual pins**: numbers 19..24 read any engine output inside the chip | +59 cells, 520 um2 | pin matrix has no proof today; a small combinational one is easy | **do it**: flags between engines with no pad |
| FIFO link: engine A's received bytes go straight to B's transmit FIFO (bridge, repeater, converter with no host) | +24 cells, 360 um2 plus a control bit | FIFO push/pop proof, about an hour | do it if the detector's byte mover is built: it is the same block |
| Start both engines on the same clock (one write) | about 20 cells (estimate) | trivial | cheap, useful for two-engine protocols |

## 5. Loopback self-test: no hardware needed

The pin matrix already lets an input read any of P5..P18, including a pin the chip itself drives
(`pin_level` in `src/pin_matrix.v`). Engine 0 running `uart_tx` on a pin and engine 1 running `uart_rx` on the same pin
is a self-test with zero wires and zero added cells; the same works for CAN and USB token pairs. Recommendation: **add
`sw/host/selftest.py` and one cocotb test** (check ID, write and run the pairs, compare bytes). It is also the only
functional check of the table storage on silicon, which matters more with latches.

## 6. Logic-analyzer capture: no hardware needed

[`capture/capture.sm`](capture/capture.sm) (10 states) waits for a low level and then records one input with an even
2-tick spacing, 8 samples per byte, up to 30 MS/s.

* Checked on the real `engine_slice` (`capture/run.sh`, yosys SAT): for every input waveform, each pushed byte is 8 inputs
  exactly 2 clocks apart and pushes are 16 clocks apart, over 44 clocks (**bounded**). A program with uneven spacing is
  rejected. Not run in the cocotb suite; overflow and host draining are not covered.
* Limits: one channel; 64 samples in the FIFO; continuous capture only up to what SPI drains (about 7 MS/s, estimate).
* **Recommendation: ship it as a program** (a free extra "protocol" for the write-up).
* A deeper, multi-channel capture mode would reuse an idle engine's table as a 1,600-bit buffer (a write path and address
  counter into `table_mem`, readback as in section 7). Estimate 200 to 400 cells plus a new proof of the table's write
  rule. Only worth it if there is spare time.

## 7. Table readback and checksum

| Option | Cost (`features.py`) | Note |
|---|---|---|
| Separate read multiplexer for the host | 5,600 cells, 52,000 um2 | too expensive |
| Reuse the engine's read multiplexer while it is disabled | +155 cells per engine and 160 cells in total for the byte multiplexer | adds a level on the next-state path; the engine must reload state 0's word before release; engine proof changes |
| XOR/rotate checksum of committed words | 42 cells, 720 um2 | checks the SPI transfer and commit, **not** the storage |
| Readback of state, `c0`, `c1` (debug; `STATUS` only says busy) | 21 cells, 350 um2 | best value for bring-up |

Recommendation: add the **state/counter registers**. For the table itself rely on the loopback self-test; do the shared
multiplexer readback only if latches are adopted and silicon debug of individual words is wanted.

## 8. New conditions (`crc_ok`, stuff error): register them

Already planned for the three free condition codes. Measured warning: wiring `crc_ok` straight into the condition select
(it is a 16-bit mask and compare) makes it the longest path, **+1.4 ns here, about +2 ns real**. Take it through a
flip-flop (`flagsreg` in `variants/make_engine.py`); see the table in section 3.

## 9. Other variants not discussed, estimated only

| Idea | Estimate | Verdict |
|---|---|---|
| Host writes with address auto-increment (fewer SPI transfers to load a table) | ~30 cells | nice, low value |
| Byte-wide latch writes straight from SPI, no 56-bit staging register | saves ~4,000 um2 once | only after latch tables work |
| Glitch filter (majority of 3) on engine inputs | ~15 cells per input, 1 clock more delay | useful on real CAN/1-Wire wiring |
| Complemented copy of `line` (USB D-, already on the protocol wish list) | ~20 cells | worth it |
| Clock-gating cells instead of latches | 49 um2 flip-flop vs 27 um2 latch per bit | latches are better |

## 10. SRAM macros for the state tables

**Allowed and supported, but not worth it for this design now.** (Web pages read 2026-12-21/22; sizes and timing are
from the PDK's LEF and datasheet text on GitHub. No PDK was downloaded and nothing below was tried in the flow.)

### What the sources say

| Question | Finding | Source |
|---|---|---|
| Allowed? | "Yes, you can use the IHP SRAM macros, including more than one, as long as everything fits in your tiles and passes the Tiny Tapeout precheck." | [competition FAQ](https://blog.janestreet.com/protocol-emulator-asic-competition/) |
| On CMOS5L? | `sg13cmos5l_sram` is a symbolic link to the sg13g2 SRAM library: same macros, same views | [IHP-Open-PDK, dev branch](https://github.com/IHP-GmbH/IHP-Open-PDK/tree/dev/ihp-sg13cmos5l/libs.ref) |
| Tiny Tapeout example | a CMOS5L project with a 256x16 macro; "this design has not been proven in silicon yet"; power from vertical Metal4 stripes, with an extra stripe-extension step, Magic DRC switched off and illegal overlaps ignored | [ttihp-cmos5l-sram-example](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example) |
| Open problems | three open issues about IR-drop failures and power stripes over the macro (titles read, not the text) | [its issues](https://github.com/TinyTapeout/ttihp-cmos5l-sram-example/issues) |
| Tiny Tapeout's own advice | integration "is not trivial"; "rough guidance only, and is subject to change" | [memory page](https://tinytapeout.com/specs/memory/) |
| Silicon | a 1024x8 macro worked on an sg13g2 shuttle; no CMOS5L silicon found | [memory page](https://tinytapeout.com/specs/memory/), [project](https://www.tinytapeout.com/chips/ttihp0p2/tt_um_urish_sram_test) |

### Sizes that could hold a table

We store 32 words per engine of 51 bits, of which 47 are used (section 1).

| Macro (`RM_IHPSG13_...`) | um2 (LEF) | Clock to data, slow corner | Holds |
|---|---:|---:|---|
| 1P 64x64_c2 | 50,500 | 5.2 ns | one engine, half used |
| 1P 256x48_c2 | 70,800 | 5.3 ns | **all four engines' tables** (47 used bits fit) |
| 1P 256x64_c2 | 93,200 | 5.2 ns | four engines, 64 states each |
| 2P 64x32_c2 | 52,600 | 5.3 ns | too narrow: two needed (105,000) |
| 2P 64x22_c2 | 39,400 | 5.2 ns | too narrow: three needed |

Files: [lef](https://github.com/IHP-GmbH/IHP-Open-PDK/tree/main/ihp-sg13g2/libs.ref/sg13g2_sram/lef),
[doc](https://github.com/IHP-GmbH/IHP-Open-PDK/tree/main/ihp-sg13g2/libs.ref/sg13g2_sram/doc). `A_DLY` must be tied to 1.

### Against latch tables

A 32 x 51 latch table with its read multiplexer is about 59,000 um2 of cells (46,000 measured here, the multiplexer
estimated from the `lateselect` row), about 113,000 um2 of floor at 60 % placement density. A 64x64 macro with a margin
around it is about 70,000 um2. So SRAM would save roughly 40,000 um2 per engine, **about 9 % of the die for two
engines**, on top of nothing else. One shared 256x48 for four engines would save far more.

### The read port is the real problem

The engine evaluates its conditions, picks the next state and needs that state's whole word **in the same clock**. An
SRAM gives the word one clock later, one address per clock.

| Way out | Cost |
|---|---|
| Read on the clock edge after the choice, act the clock after (the `twophase` variant of section 3) | 2-clock minimum state time; pins move one clock later |
| Clock the SRAM on the falling edge | does not fit: next-state logic (about 8 ns) + access 5.2 ns + block logic in 16.6 ns |
| Read all three possible next words early | three reads: 3-clock minimum, more logic |
| Several engines sharing one macro | each engine waits for its slot: states would no longer last exactly their dwell, unless ticks are locked to slots |

### Proof impact

Large. The engine's table input becomes a memory with a clocked read port: the golden model, its induction invariant and
all program proofs change, the macro itself is trusted through a behavioural model, and sharing a macro breaks dwell
exactness (P3) unless a new scheduler is proved too. With latches, only `table_mem` changes and no engine proof moves.

### Unknown

Whether two macros can be powered cleanly in this flow (the open issues); the halo needed; routing over an 8x4 tile with
a 784 um wide macro; timing on CMOS5L as opposed to the sg13g2 views; whether precheck passes unchanged.

**Recommendation: use latch tables; do not use SRAM for this submission.** It would pay off for four or more engines or
for 64 or more states, at the price of the engine's timing model and most of the proofs, with 27 days left and an
unproven power hookup. Worth one sentence in the write-up, as a measured decision.

## Reproduce

```sh
export YOSYS=yowasp-yosys     # any yosys 0.40+
sh explore/storage.sh         # section 1
sh explore/engines.sh         # section 2 (about 15 minutes)
sh explore/timing.sh          # section 3 (about 15 minutes)
sh explore/equiv.sh           # behaviour-preserving variants against src/
python explore/features.py    # sections 4 and 7
sh explore/capture/run.sh     # section 6
sh explore/variants/table_latch.sh   # needs yowasp-sby and z3
```
