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
