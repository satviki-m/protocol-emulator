# Verification

What has been checked, how, under which assumptions, and what has not. Everything here comes from this repository; the
claim table is also in [README section 9.4](../README.md#94-what-is-proved-and-what-is-tested).

| Word | Meaning here |
|------|--------------|
| **proved** | k-induction on the RTL: holds at every clock, for all inputs allowed by the stated assumptions |
| **bounded** | a bounded model check: holds up to a number of clocks, or for chosen values |
| **tested** | simulation with chosen or random stimulus |
| **not checked** | nothing in the repository checks it |

Written for the tree at `d4a50eb`.

**Short version.** The engine is proved equal to a second description of it for any program table; 17 of the 35 programs
have proofs of parts of their wire behaviour (two through an identical table), and one more a bounded check. The host interface, FIFOs, tick generator and pins are only tested.
Nothing has run on an FPGA board or silicon, or against a real device. There is one known RTL defect and one known hole
in the proofs (section 6).

## 1. Tools

| What | Tool | Where it runs |
|------|------|---------------|
| Proofs | SymbiYosys, `smtbmc` with z3, on Yosys | `.github/workflows/formal.yaml` (tools from `YosysHQ/setup-oss-cad-suite`, version not pinned) |
| Simulation | cocotb 2.1.0, Icarus Verilog (`test/requirements.txt`) | `.github/workflows/test.yaml` |
| Host software and detector model | Python `unittest` | `.github/workflows/host.yaml` |
| Layout, DRC, LVS, precheck, gate-level test | Tiny Tapeout `tt-gds-action` | `.github/workflows/gds.yaml` |

Each proof folder has a `run.sh`: `sh formal/<name>/run.sh sby` (or `yowasp-sby`). CI does **not** yet run `formal/ws2812`,
`formal/hc595`, `formal/servo` or `formal/midi`.

## 2. Formal: the engine and blocks, for any program table

The table is an unconstrained constant, so these cover programs nobody has written yet. "Depth" is the induction depth.

| Job | Claim | Kind | Assumptions | Shown not to be empty by |
|-----|-------|------|-------------|--------------------------|
| `engine` | `engine_slice` matches a golden model: state, dwell, counters, pins, shift registers, both pipelines, host handshakes | **proved**, depth 4, at 4 and 32 states (the chip has 32) | reset first; CRC width 1 to 16 | cover trace (4 states); five broken engines rejected |
| `rx_engine` | received byte, stuff error, CRC, bytes pushed and bit count match a reference receiver written from the protocol rules | **proved**, depth 4, 4 states | reset first; CRC width 1 to 16 | cover trace |
| `blocks` stuffing, destuffing, NRZI | no run over the limit on the wire; round trip returns the data; violations flagged | **proved**, depth 4 to 6, CAN and USB limits | reset first | no cover or mutant |
| `blocks` whole frame | a frame through both pipelines comes back with the same data and a good CRC | **bounded**: all data, 11 bits (USB) and 12 bits (CAN) only | zero-delay link | no cover or mutant |
| `blocks` CRC values | CRC-15/CAN, CRC-5/USB, CRC-16/USB give the published check values | **tested** (fixed vectors) | | |

Not covered by `engine`: table memory, FIFOs, tick generator, input synchronizers, pin matrix, host interface.

## 3. Formal: programs on the real engine

The engine RTL with one compiled table fixed in it, against a monitor written for the protocol. For UART transmit, SPI
and I2C, helper invariants are generated from the table (`sw/compiler/invgen.py`); they are asserted and proved like any
other property, so a wrong one makes the job fail.

| Program | Claim | Kind | Main assumptions | Cover | Mutants run every time |
|---------|-------|------|------------------|:-----:|:----------------------:|
| `uart_tx` | the line is the 8N1 frame for every byte sequence and tick pattern | proved, depth 8 | the FIFO holds a byte until taken | yes | none |
| `uart_rx` | glitch rejection, sample instants, the byte delivered only with a high stop bit, framing flag; any waveform | proved, depth 4 | reset first | yes | 4 |
| `spi_master_mode0` | framing, MOSI bits and edges, received byte equals the sampled MISO | proved, depth 8 | FIFO holds its byte | yes | none |
| `spi_peripheral_mode0` | both directions against a mode 0 controller | proved, depth 4 | each SCK level lasts 4 ticks or more; a reply is queued 8 ticks ahead; whole bytes only (no chip select) | yes | 4 |
| `i2c_master_write1` | start, data, ACK or NACK, stop | proved, depth 8 | the target pulls SDA only in the ACK slot; no clock stretching | yes | one, in the workflow |
| `i2c_master_arb` | the same, plus releasing the bus on lost arbitration | proved, depth 8 | another master acts only inside the address, data and ACK window | yes | none |
| `can_frame_tx` | every bit from start of frame to the last CRC bit, stuff bits, arbitration, result byte | proved, depth 4 | reset first | **no** | 2 |
| `can_frame_rx_var` | after which data bit each byte is delivered, any waveform and length | proved, depth 4 | reset first | **no** | 2 |
| `usb_ls_token_rx`, `_eop` | after which data bit each byte is delivered, its contents, CRC-5 and stuff status | proved, depth 4 | reset first | yes | 2 and 3 |
| `ws2812_tx`, `sk6812_tx` (not in CI) | the line, for every byte sequence, host timing and tick pattern: three equal phases a bit, MSB first, otherwise low | proved, depth 4 | reset first | yes | 3 each |
| `hc595_tx` (not in CI) | 8 clock edges a byte, MSB first, data held while the clock is high, latch only after the last byte | proved, depth 4 | reset first | yes | 4 |
| `servo_tx` (not in CI) | high for 521 + 2v ticks for every value v, then low for 8209; low otherwise | proved, depth 4 | reset first | **no** | 3 |
| `midi_tx`, `midi_rx` (not in CI) | the compiled tables are identical to `uart_tx` and `uart_rx`, so those proofs apply | comparison | those of the UART proofs | as UART | as UART |
| `usb_ls_token_tx` | line levels equal `sw/model/usb_token.py` | **bounded**: six tokens, every cycle a tick | the host offers the four bytes in order | n/a | 1 |

The receive proofs say what is delivered for whatever arrives. They do **not** say the sample points sit inside each bit
of a real waveform; that is tested only.

## 4. Simulation

**Directed tests** (`test/test.py`, 42 tests, in CI): each protocol against a Python model of the other side, the host
interface, FIFO overflow flag from reset, interrupt level, two engines watching each other, clock skew for USB, error
frames. No model is of a real device.

**Random tests** (`test/run_random.py`, `test/test_random.py`; **not run by CI**): the whole chip against a
cycle-accurate Python model (`test/chip_model.py`), every output pin on every clock, with random tables, data, timing
and SPI host traffic, and each shipped program. It prints a functional coverage report. `test/mutate_random.py` breaks
single lines of the RTL and expects the random test to notice each. The model was written from the RTL, so this finds
disagreement between two descriptions, not a wrong intention.

**Host software** (`sw/tests/`, in CI): compiler and upload images, the MicroPython library and web page against a fake
chip. Never on a board. `test_bringup.py` runs the demos of [bringup.md](bringup.md) on the whole-chip model; it is skipped
unless `BRINGUP=1`, so CI does not run it.

**Protocol auto-detection** is a Python model only, with synthetic waveforms; accuracy numbers are in
[autodetect.md](autodetect.md), section 7a. No RTL for it is in the chip.

**Programs without a behavioural test** in `test/test.py`: `i2c_master_arb`, `i2c_master_write1`, `usb_ls_token_tx`
(formal jobs only, apart from the random test).

## 5. Physical

* Last finished layout run quoted in the README (commit `ef7188e`): DRC, LVS and antenna checks passed, about 39 % of the
  area used, **setup timing failed** at the slow corner (-2.6 ns at 60 MHz). Later timing changes are not measured here.
* Precheck and gate-level simulation have not run on this design (they passed for an early placeholder design).
* No netlist equivalence check of the whole chip. No silicon, pad speed or jitter data.

## 6. Known defects and gaps

**Defects**

* `src/byte_fifo.v` computes `full` at the wrong width. After the pointers wrap, a full FIFO accepts a ninth byte, which
  overwrites the oldest, with no overflow flag. The directed overflow test starts from reset and passes. The random test
  reports it; `--allow-fifo-bug` makes the model copy the defect.

**Holes in the proofs**

* **`formal/can_tx` passes even if the transmitter never sends, and `formal/can_rx` passes even if the receiver never
  receives.** Reproduced: with the first state's arc changed to `never`, both jobs report a successful proof. Every claim
  is conditional on the engine sending or delivering something, and neither job has a cover trace or a property that it
  eventually does. Their mutants break *what* happens, not *whether*. A cover job like the other programs' would close it.
* A mutant counts as rejected when the proof ends in FAIL **or UNKNOWN**. UNKNOWN means induction did not close, which
  is weaker evidence than a counterexample.
* The `blocks` jobs have neither cover traces nor mutants.
* `uart_tx`, `spi_master_mode0` and `i2c_master_arb` have covers but no mutant run in CI. README section 11 and
  `experiments/` mention mutants run by hand once.

**Not proved at all**

* Table memory, FIFOs, tick generator, input synchronizers, pin matrix, host SPI and registers.
* Two engines together: pins shared, one reading the other.
* 18 of the 35 programs have no formal result (section 3 lists the 17 that have one).
* `explore/` holds further checks of design variants (an equivalence proof of engine variants, a capture program). CI runs
  none of them, and they are not claims about the chip in `src/`.

**Limits of the method**

* The golden engine model, the whole-chip model, the peer models, the monitors and the RTL were written in the same
  project, largely by AI agents ([ai-usage.md](ai-usage.md)). Agreement between them is not independent confirmation.
* There is no code coverage number.

## 7. Reproducing

```sh
sh formal/engine/run.sh sby            # and each other folder under formal/
cd test && make                        # directed tests (cocotb + Icarus)
python test/run_random.py              # random whole-chip test (Icarus only)
python test/mutate_random.py           # does the random test notice a broken chip
python -m unittest discover -s sw/tests
```
