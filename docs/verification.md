# Verification

What has been checked, how, under which assumptions, and what has not. Everything here comes from this repository; the
older claim table is in [history.md, section 9.4](history.md#94-what-is-proved-and-what-is-tested).

| Word | Meaning here |
|------|--------------|
| **proved** | k-induction on the RTL: holds at every clock, for all inputs allowed by the stated assumptions |
| **bounded** | a bounded model check: holds up to a number of clocks, or for chosen values |
| **tested** | simulation with chosen or random stimulus |
| **not checked** | nothing in the repository checks it |

Updated for the version with the 2048-byte send queue. The code coverage figures are still those of commit
`479c304`, before it.

**Short version.** The engine is proved equal to a second description of it for any program table; 44 of the 56 programs
have proofs of parts of their wire behaviour (two through an identical table), one more has a bounded check, and 11 have
neither. The host side (SPI slave, registers, byte FIFOs, pin matrix) is proved block by block. Of the protocol detector,
**the transmit gate, the controller and parts of the measurement are proved**; recognition itself is tested only. Nothing has run on an FPGA board or silicon, or against a real
device. The biggest gaps are in section 6.

## 1. Tools

| What | Tool | Where it runs |
|------|------|---------------|
| Proofs | SymbiYosys, `smtbmc` with z3, on Yosys | `.github/workflows/formal.yaml` (tools from `YosysHQ/setup-oss-cad-suite`, version not pinned) |
| Simulation | cocotb 2.1.0, Icarus Verilog (`test/requirements.txt`) | `.github/workflows/test.yaml` |
| Host software and detector model | Python `unittest` | `.github/workflows/host.yaml` |
| Layout, DRC, LVS, precheck, gate-level test | Tiny Tapeout `tt-gds-action` | `.github/workflows/gds.yaml` |

Each proof folder has a `run.sh`: `sh formal/<name>/run.sh sby` (or `yowasp-sby`), and `formal.yaml` runs every one of
them. A further CI job, `formal/vacuity.sh`, requires a program suite to fail for a program that does nothing (not
`midi`, which is a table comparison).

## 2. Formal: the engine and blocks, for any program table

The table is an unconstrained constant, so these cover programs nobody has written yet. "Depth" is the induction depth.

| Job | Claim | Kind | Assumptions | Shown not to be empty by |
|-----|-------|------|-------------|--------------------------|
| `engine` | `engine_slice` matches a golden model: state, dwell, counters, pins, shift registers, both pipelines, host handshakes, pulse-width timer | **proved**, depth 4, at 4 and 32 states (the chip has 32) | reset first; CRC width 1 to 16 | cover trace (4 states); 17 broken engines rejected |
| `rx_engine` | received byte, stuff error, CRC, bytes pushed and bit count match a reference receiver written from the protocol rules | **proved**, depth 4, 4 states | reset first; CRC width 1 to 16 | cover trace |
| `blocks` stuffing, destuffing, NRZI | no run over the limit on the wire; round trip returns the data; violations flagged | **proved**, depth 4 to 6, CAN and USB limits | reset first | no cover or mutant |
| `blocks` whole frame | a frame through both pipelines comes back with the same data and a good CRC | **bounded**: all data, 11 bits (USB) and 12 bits (CAN) only | zero-delay link | no cover or mutant |
| `blocks` CRC values | CRC-15/CAN, CRC-5/USB, CRC-16/USB give the published check values | **tested** (fixed vectors) | | |

Not covered by `engine`: table memory, tick generator, input synchronizers. The other blocks:

| Job | Claim | Kind | Assumptions | Shown not to be empty by |
|-----|-------|------|-------------|--------------------------|
| `host`: SPI slave | SPI mode 0 traffic becomes the right register accesses, and reads return the value, for any bytes and timing | **proved** | each SCK level lasts **3 chip clocks or more**; metastability not modelled | cover; 3 broken copies |
| `host`: registers | every register, write and read; pulses go to the selected engine only; a running engine's table is never written | **proved**, including the pulse-timer registers; the detector's registers `0x28` to `0x2F` are not in the reference | | 5 broken copies |
| `host`: pin matrix | routes as its header says, for every assignment | **proved** (combinational) | | 2 broken copies |
| `host`, `byte_fifo`: FIFO | level, empty, full, oldest byte, sticky overflow, after any history | **proved** | | cover with wrapped pointers; broken copies |
| `byte_fifo` with `deep` | order of the data | **bounded**, 20 cycles; not in CI | | |
| `sram_fifo` | the 2048-byte send queue delivers every byte once and in order, never overflows, and `rewind` gives the marked byte and all after it again | **proved** | a byte memory with one access a clock (proved of `queue_sram`, next row) | cover; 12 broken copies |
| `queue_sram` | two bytes in each 16-bit SRAM word make the byte memory that `sram_fifo` assumes: a byte read comes back in the next clock whatever was written to its neighbour, and stays until the next read | **proved** | the SRAM block behaves as the operation table of its data sheet (as `test/sram_model.v`); no read and write in one clock (proved of `sram_fifo`) | cover; 7 broken copies |
| `tx_gate` | the detector's two bus pads never drive high, and pull only when a signature matched, frames are confirmed, the enable pin is high and was low since reset, and the bus has been quiet; transparent with the detector off | **proved** | the block alone: its inputs are free, so not what the detector reports on them | cover; 6 broken copies |
| `autodetect` | the detector's controller: off unless asked; a host stop holds; writes only the registers it needs, only to a stopped engine, never open drain; pads pulled only for a matched I2C, CAN or UART signature; bytes move safely | **proved** | the measurement is left free; that the states after a program load are reachable is not checked | 8 broken copies |
| `known` | the detector says known only while enough frames have ended well since the last time a rule of the protocol was broken (UART, UART with parity, SPI, I2C, CAN), judged by a separate checker written from the rules | **proved**, for any signal | what the controller hands over, which `autodetect` proves; the CAN verdict is the receiver's CRC | covers: each protocol does become known; 11 broken copies |
| `clean_uart` | a clean 8N1 signal is measured right, loads the UART receiver with the right timing within 648 clocks, never has a frame counted wrong, and is known from its 16th frame on | **proved**, for signals of any length: 52 jobs that build on each other | the class of signals in [autodetect.md](autodetect.md#4a-what-known-means-and-what-is-proved-about-it); that the receiver delivers its bytes rightly comes from `uart_rx`; the arithmetic between the parts is a unit test | real signals simulated through the assumptions and invariants; 8 broken copies |
| `two_engines` | neither engine can disturb the other: two copies of the whole chip, where the other engine does anything at all (its outputs are free, different in each copy) and the host does anything to it, keep the watched engine exactly the same, every clock: every setting, strobe, pin and byte it is given, every pin it drives at the pad, everything the host reads about it; both ways round | **proved**, depth 4 | the same outside pins and the same host operations for the watched engine; the other engine enabled only on pins the watched one does not use (sharing a pin is a link on purpose); detector off (it never starts without P4 or a host start: `autodetect`); the same power-up state; an engine is a deterministic circuit, so one copy of the watched engine stands for both | cover; 7 planted bugs in the register map, the wiring and the pin matrix |
| `blocks`: tick generator | a tick every `period` clocks, or `period` and `period + 1` in turn | **proved** | | cover |
| `detect_measure` | a bit time is at least 4 clocks and its counter stays below it; sampling is in mid-bit; frame length 0 or 7 to 12, and none under 12 good frames; transmit confirmation only after 31; no verdict on under 8 changes | **proved** | inputs as the glitch filter leaves them, controller sequence assumed | 4 broken copies |
| `detect_measure`, clean signal | on a signal with a bit time of 4 to 7 clocks and any data, the measured time is never shorter, and exact once a single bit was seen | **bounded**: 60 clocks | not the protocol name or the frame length | cover; 2 broken copies |

## 3. Formal: programs on the real engine

The engine RTL with one compiled table fixed in it, against a monitor written for the protocol. For UART transmit, SPI
and I2C, helper invariants are generated from the table (`sw/compiler/invgen.py`); they are asserted and proved like any
other property, so a wrong one makes the job fail.

| Program | Claim | Kind | Main assumptions | Cover | Mutants run every time |
|---------|-------|------|------------------|:-----:|:----------------------:|
| `uart_tx` | the line is the 8N1 frame for every byte sequence and tick pattern | proved, depth 8 | the FIFO holds a byte until taken | yes | none |
| `uart_rx` | glitch rejection, sample instants, the byte delivered only with a high stop bit, framing flag; any waveform | proved, depth 4 | reset first | yes | 4 |
| `spi_master_mode0` | framing, MOSI bits and edges, received byte equals the sampled MISO | proved, depth 8 | FIFO holds its byte | yes | none |
| `spi_master_mode1` to `3`, `spi_peripheral_mode1` to `3` (`formal/spi_modes`) | the same as for mode 0, each against the rules of its mode | proved, depth 4 to 8 | those of the mode 0 proofs | yes | 4 each |
| `spi_peripheral_mode0` | both directions against a mode 0 controller | proved, depth 4 | each SCK level lasts 4 ticks or more; a reply is queued 8 ticks ahead; whole bytes only (chip select held low) | yes | 4 |
| `i2c_master_write1` | start, data, ACK or NACK, stop | proved, depth 8 | the target pulls SDA only in the ACK slot; no clock stretching | yes | one, in the workflow |
| `i2c_master_arb` | the same, plus releasing the bus on lost arbitration | proved, depth 8 | another master acts only inside the address, data and ACK window | yes | none |
| `can_frame_tx` | every bit from start of frame to the last CRC bit, stuff bits, arbitration, result byte; starts only after 11 recessive bits; goes back to the first byte after a lost arbitration | proved, depth 4 | reset first | a whole frame | 4 |
| `can_frame_rx_var` | after which data bit each byte is delivered, any waveform and length, remote frames and DLC 9 to 15 included | proved, depth 4 | reset first | a whole frame | 3 |
| `can_frame_rx_ack` | the same bytes and status as `can_frame_rx_var`; the bit after the CRC field taken as the delimiter; `line` low exactly from the 3rd to the 11th tick after it (one bit time), only when the CRC is good and no stuffing error was seen, so every good frame acknowledged once; on four scripted frames, low exactly in the ACK slot on the bus (one tick late) or not at all | proved, depth 4 | reset first; `crc_ok` and `stuff_error` right (proved in `rx_engine`) | a whole frame, acknowledged | 7 |
| `usb_ls_token_rx`, `_eop` | after which data bit each byte is delivered, its contents, CRC-5 and stuff status | proved, depth 4 | reset first | yes | 2 and 3 |
| `ws2812_tx`, `sk6812_tx` | the line, for every byte sequence, host timing and tick pattern: high, data and low phases of a bit, MSB first, otherwise low | proved, depth 4 | reset first | yes | 3 each |
| `hc595_tx` | 8 clock edges a byte, MSB first, data held while the clock is high, latch only after the last byte | proved, depth 4 | reset first | yes | 4 |
| `servo_tx` | high for 521 + 2v ticks for every value v, then low for 8209; low otherwise | proved, depth 4 | reset first | **no** | 3 |
| `servo_rx` | one byte per input pulse, equal to its length in ticks | proved | levels of 3 ticks or more | yes | 3 |
| `nec_rx` | every result byte and frame marker, for any threshold | proved | levels of 4 ticks or more | yes | 3 |
| `dht_rx` | the start signal, every result byte and timeout marker | proved | levels of 4 ticks or more | **no** | 3 |
| `hc165_rx` | the load pulse, 8 clock edges a byte, the bytes read, for any input | proved | reset first | yes | 3 |
| `i2s_tx` | bit clock, word select and data for every byte sequence and host timing | proved | reset first | yes | 3 |
| `onewire_master` | reset, slot and sample timing and the bytes read, for any command, data and bus behaviour | proved | reset first | yes | 5 |
| `ps2_rx` | parity and stop checks and the byte read; recovery to idle for any waveform | proved | for bytes: a device within the protocol's clock timing | **no** | 3 |
| `i2c_target` | SDA pulled only in the ACK clock of a matching write address or of its data bytes, low a tick before SCL rises; each data byte pushed once, right; waits for a START between transfers | proved | the master: SCL levels of 4 ticks or more, SDA steady 2 ticks before SCL rises, START and STOP only where the program allows, bus free 3 ticks before a START | yes | 8 |
| `lin_tx` | break, delimiter and 8N1 bytes for every command and data byte, host timing and tick pattern | proved | reset first | yes | 5 |
| `dmx_tx` | break, mark after break and 8N2 slots, likewise | proved | reset first | yes | 5 |
| `swd_master` | SWCLK, the bits written and read, for any target | proved | reset first; input 2 is `line` through two flip-flops | yes | 4 |
| `i2s_rx` | bit clock, word select, the bytes read, for any tick pattern and data | proved | reset first | yes | 3 |
| `midi_tx`, `midi_rx` | the compiled tables are identical to `uart_tx` and `uart_rx`, so those proofs apply | comparison | those of the UART proofs | as UART | as UART |
| `i2c_master` | every command against the I2C pin rules, including ACK, NACK, clock stretching and minimum clock times, for any behaviour of the bus | proved, depth 4 | reset first | yes | 5 |
| `uart_tx_parity`, `uart_tx_2stop` | the line is the frame with its parity bit, or with two stop bits, for every byte sequence, host timing and tick pattern | proved, depth 4 | reset first | yes | 7 together |
| `uart_rx_parity` | delivered exactly when the parity and the stop bit are right, even and odd; any waveform | proved, depth 4 | reset first | yes | 4 |
| `spi_master_long_mode0` to `3` | chip select, clock edges, bits out and bytes in, for messages of any length | proved, depth 4 | the FIFO holds its byte | yes | 5 each |
| `ps2_tx` | both lines at every tick, every bit, the acknowledge | proved, depth 4 | the device holds each clock level for 8 ticks (16 us) or more | yes | 5 |
| `usb_ls_token_tx` | line levels equal `sw/model/usb_token.py` | **bounded**: six tokens, every cycle a tick | the host offers the four bytes in order | n/a | 1 |

The receive proofs say what is delivered for whatever arrives. They do **not** say the sample points sit inside each bit
of a real waveform; that is tested only.

## 4. Simulation

**Directed tests** (`test/test.py`, 65 tests, and `test/test_detect.py`, 2, in CI): each protocol against a Python model
of the other side, the host interface, FIFO overflow flag from reset, interrupt level, two engines watching each other,
clock skew for USB, error frames. The two detector tests go through the chip's pins only: a UART and a made-up protocol
are found, reported on `P5`, and `P12` is pulled only when the safeguards hold. They are skipped on the gate netlist. No
model is of a real device.

**Random tests** (`test/run_random.py`, `test/test_random.py`; in CI, `coverage.yaml`): the whole chip against a
cycle-accurate Python model (`test/chip_model.py`), every output pin on every clock, with random tables, data, timing
and SPI host traffic, and each shipped program. It prints a functional coverage report. `test/mutate_random.py` breaks
single lines of the RTL and expects the random test to notice each. The model was written from the RTL, so this finds
disagreement between two descriptions, not a wrong intention. The model includes the pulse timer, the protocol detector
and its transmit gate (`test/detector_model.py`, written to follow the RTL clock by clock). With
all 56 programs: **108 of 108 sessions** (8.0 million clocks) agree and all 271 functional coverage bins are hit; 22 of 22
planted bugs are caught. The detector's part is a comparison with a second description of
the same RTL, not with the Python model of section 4a.

**Coverage** (Verilator, `coverage.yaml`, commit `479c304`, directed and random cocotb tests): **97.6 % of lines** (525 of
538), **97.9 % of branches** (706 of 721), **92.9 % of toggles** (12,584 of 13,548). Every engine, host and pin module has
all lines and branches covered; what is missing is in the detector (`detect_measure` 92 % of lines, `autodetect` 98 %).

**New program tests.** Besides the plain exchange they check the rules of the bus: `test_spi_master_modes` the set-up and
hold time at every sampling edge; `test_i2c_fast_mode` every fast-mode time limit at 390 kHz; `test_usb_host_transactions`
the turnaround times, the published CRC5 and CRC16, and that a NAK, a damaged packet and silence are **not** acknowledged;
`test_ethernet_tx` every half bit, the preamble, the end-of-frame pulse and the CRC-32 of whole frames, up to 1500 data
bytes; `test_can_tx_retries_after_arbitration` that a frame that lost the bus is sent again, unchanged, with no help from
the host.

**Host software** (`sw/tests/`, in CI): compiler and upload images, the MicroPython library and web page against a fake
chip. Never on a board. `test_bringup.py` runs the demos of [bringup.md](bringup.md) on the whole-chip model; it is skipped
unless `BRINGUP=1`, so CI does not run it.

**Protocol auto-detection.** The Python model is tested with synthetic waveforms; accuracy numbers are in
[autodetect.md](autodetect.md), section 7a. The RTL is in the chip (section 11 there). It is
tested by the two tests in `test_detect.py`, clock by clock by the random test, and its decisions are compared with the
Python model by `sw/model/stress_rtl.py`.

**Pulse-width timer.** Inside the `engine` proof. `servo_rx`, `nec_rx` and `dht_rx` use it, each with a proof and a test.

**Programs without a behavioural test** in `test/test.py`: `i2c_master_arb`, `i2c_master_write1`, `usb_ls_token_tx`
(formal jobs only, apart from the random test).

## 4a. Detector accuracy and false confidence

Synthetic waveforms, 100 cases per kind of traffic and condition; how often the Python model is **right**, says
**unknown** (safe), makes a wrong **guess** (flagged as inferred, or only matched), or is **wrong but says known**, at any moment.

| Run | cases | right | unknown | guess | wrong-known |
|-----|------:|------:|--------:|------:|------------:|
| `sw/model/stress.py`, seeds 0 to 99 | 12,000 | 81.4 | 18.2 | 0.38 | **0** |
| the same, seeds 5000 to 5099 | 12,000 | 81.4 | 18.3 | 0.36 | **0** |
| `sw/model/stress_extra.py`, seeds 0 to 99 | 9,800 | 74.9 | 24.2 | 0.86 | **0** |
| the same, seeds 5000 to 5099 | 9,800 | 74.6 | 24.3 | 1.06 | **0** |

(Percent.) `stress_extra.py` adds traffic no receiver fits (WS2812, PWM, pulse distance, a lone clock, a quadrature
encoder, random bits on a standard bit grid), two-wire cases, inverted and two-stop-bit serial, slow rising edges and a
sender 3 % off. It found that **random bits on a standard grid were believed**: about a third got a receiver, 3.7 % of
them as a known UART, because 8 good frames in a row happen by chance. The model then asked for **12**, which left
0.3 %, and now checks every frame after the match as well, which left none. Before that check 0.06 to 0.16 % of the answers in
these sets were wrong and called known; it cost about 2.5 points of "right", in short or very jittery captures.

The RTL asks for 12 as well (`FRAMES_NEEDED` in `src/detect_measure.v`). The table is the model's. A sample of the
`stress.py` cases is decided by the Verilog too, with `sw/model/stress_rtl.py`, which compares it with the model field by field.

What is left are guesses: I2C hit by long spikes is sometimes taken for a serial signal; a short piece of 1 Mbit/s UART can
match CAN (it is not called known); a quadrature encoder is read as a serial signal now and then. Slow edges, as on a weak
open-drain pull-up, turn about half of the answers into "unknown". None of this says how a real wire behaves.

## 5. Physical

| Run | Result |
|-----|--------|
| gds on pull request 5, commit `91e5041` | layout, precheck and gate-level test passed; **60 MHz met** at the slow corner |
| the same run | 2.17 ns of slack at the slow corner (about 69 MHz); no hold violations; 65 % of the 8x4 core, about 46,500 cells without fill |
| the same run, LVS | layout and netlist match, power pins of the SRAM block included; the block itself is a black box to the check |
| before the SRAM block, commit `479c304` | passed too: 1.27 ns of slack, 49 % of the core, 39,899 cells |

Earlier runs missed 60 MHz at the slow corner (53.7 to 56.0 MHz); the fixes moved decisions into flip-flops and are
covered by the proofs and the random test. The first layout with the SRAM block routed without violations but stopped at
the IR drop report, which takes the gap between two supply pins in the block's outline for metal, and missed 60 MHz by 0.56 ns
at the slow corner. That report is now off (LVS still compares the power connections) and slow signal edges are limited.
No netlist equivalence
check of the whole chip beyond the gate-level test. No silicon, pad speed or jitter data.

## 6. Known defects and gaps

**Defects and limits found**

* The SPI proof needs SCK levels of 3 chip clocks or more (SCK at most a sixth of the chip clock). With 2, reads come back
  one bit late.
  `board.py` uses 1 MHz.
* The byte FIFO's `full` flag was wrong after its pointers wrapped, so bytes were overwritten. **Fixed**, and proved.
* The CAN proof found that a frame could start in the very clock in which a dominant pulse of more than 11 bits ended.
  **Fixed** with one more state.

**Holes in the proofs**

* Earlier, the CAN proofs passed for a program that never sends or receives, and the `cover` statements of the `blocks`
  jobs never ran. CAN progress covers, block covers and deadlines, and `formal/vacuity.sh` were added.
* In the later program proofs (those sharing `formal/progkit`, and `servo_rx`, `nec_rx`, `dht_rx`, `hc165`, `i2s_tx`, `onewire`, `ps2_rx`, `lin_tx`, `dmx_tx`, `swd`, `i2s_rx`) a
  broken program counts as rejected only with a counterexample from reset. Some older jobs still accept UNKNOWN
  (induction did not close), which is weaker evidence; the UART receive, SPI peripheral, CAN and USB receive mutants must
  also fail on scripted traffic, except one USB mutant that behaves correctly on every well-formed packet.
* A probe wire that a script fails to connect becomes a free input to the solver, which can make a proof pass for the
  wrong reason. `formal/check_undriven.sh` reads every model as it was proved and fails if any wire is used without a
  driver (CI runs it after the proofs; none today).
* `uart_tx`, `spi_master_mode0` and `i2c_master_arb` have no mutant run
  of their own in CI; `vacuity.sh` covers only the do-nothing case for them.

**Not checked**

* **That the detector recognizes correctly**, except a clean UART signal: for SPI, I2C, CAN and parity it is tested only, as
  are the detector's registers `0x28` to `0x2F`.
* Table memory, input synchronizers and `engine_block` as formal properties; the top level only for the two engines'
  independence (`two_engines`).
* Two engines together when they share a pin on purpose (one reading the other's output): tested only. That they
  cannot disturb each other otherwise is proved (`two_engines`).
* 11 of the 56 programs have no formal result at all (`usb_ls_host` and `eth_10base_t_tx` among them), and one has only the bounded check.
* `explore/` holds checks of design variants. CI runs none of them, and they are not claims about `src/`.

**Limits of the method**

* The golden engine model, the whole-chip model, the peer models, the monitors and the RTL were written in the same
  project, largely by AI agents. Agreement between them is not independent confirmation.
* The coverage figures were not re-measured for this page (section 4).

## 7. Reproducing

```sh
sh formal/engine/run.sh sby            # and each other folder under formal/
cd test && make                        # directed tests (cocotb + Icarus)
python test/run_random.py              # random whole-chip test (Icarus only)
python test/mutate_random.py           # does the random test notice a broken chip
python -m unittest discover -s sw/tests
```

## 8. Claims not re-checked

| Claim | What it rests on |
|-------|------------------|
| The detector RTL agrees with the Python model on 220,000 events | a co-simulation that is not in the repository |
| Anything about the board, MicroPython, real devices or silicon | never tried |

The detector accuracy numbers (section 4a) come from the scripts named there and can be repeated.
