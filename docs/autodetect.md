# On-chip protocol detection

**Status: in RTL** (`src/autodetect.v`, `detect_measure.v`, `tx_gate.v`; section 11), compared with the model clock by clock. It receives; it can be allowed to send only as section 6 describes. The reference model is [`sw/model/autodetect.py`](../sw/model/autodetect.py), tested by
`sw/tests/test_autodetect.py`. The chip listens to a signal it knows nothing about, sets an engine up to receive it, and
passes the bytes on, with no host.

## 1. What happens

1. **Listen** on two bidirectional pins, A = `P11` and B = `P12`, after synchronizers and a **glitch filter**: a new level
   counts once it has lasted **4 clocks** (`deglitch()`; per pin, the believed level and a 6-bit count). After an
   attempt that ends in "unknown" the next one asks for **64 clocks**, then 4 again, and so on: longer spikes do not get
   through the long filter, and signals faster than it are seen by the short one. They are inputs; bidirectional so that an allowed reply can use the same wire.
2. **Measure.** Counters and timers only; no sample buffer, no divider, no multiplier.
3. **Decide** after 255 edges on either input (all its counter holds), or after 17 ms of silence following at least 8. A
   sender that never pauses is therefore decided too.
4. **Match** the measurements against stored signatures. A match is a **known** protocol.
5. Else **infer** a way to receive it: a generic template filled with the measured parameters.
6. Else **unknown**: clear and listen again.
7. **Load** the program from ROM into engine 0 through the table write port, set its tick period and pins, and enable it
   **once both inputs have been idle** for 10 units (clocked: 4 half periods), so that it starts on a word boundary.

The engine gets no output pin, so detection never drives the signal it listens to. Traffic used for learning is not
received: the first bytes are lost.

## 2. Measurements

Listening may start in the middle of a message. Per input: the idle level (that of the latest pulse longer than a half
period, or of the latest pause on a single signal; high until one is seen), the present pulse width, the shortest pulse,
whether each level has had a pulse longer than the shortest, edges seen while the other input was high and while it was
low, and whether every burst of edges between gaps was a whole number of bytes (the burst before the first gap is not
counted).

An input is a **clock** if it has 16 or more edges and **one of its two levels never lasts longer than 1 7/8 half periods** (the room is for jitter).
The other level may: bytes of an SPI transfer are often 1 to 3 half periods apart. A gap (4 or more half periods) counts
as long too, so a wire that only carries spikes is not a clock. The other input is then data.

**Which half of the clock did the data change in?** Sender and receiver skew must not decide it, so a data edge within a
quarter half period **before** a clock edge belongs to that edge: it is held (one flag) until the quarter has passed or
the clock moves, then counted against the clock's level at that moment.

With no clock, input A is measured in **units** (the bit time):

* The unit starts as the shortest of the first 12 pulses. A much shorter one later restarts the measurement. Noise
  pushes a minimum down, so it is then refined to the average of each 8 single-unit pulses (add and shift).
* Each pulse is counted in whole units, rounding; a remainder over a quarter unit counts as "off the grid".
* A **pause** is 11 units or more. (Not 10: a zero byte with even parity holds the line low for 10.)
* **Frame trials** run side by side for frame lengths 7 to 12, and have **no timers**. The bit-time counter, which
  restarts on every edge, gives one **mid-bit strobe** as it passes half a unit (`mid_bits()`). A trial takes an edge
  leaving idle as a start bit, counts `length - 1` strobes, and checks that the line is idle at the next one, the middle
  of the last bit. A failed frame just tries the next edge, so a trial finds its own alignment in traffic that never
  pauses. The length with the longest unbroken run of good frames is the frame length if that run is **12 or more**
  (on a tie the shortest, except that a tie with 11 is 11 unless 10 is in it: 8E1 frames also pass as shorter ones). The run counts saturate at 15.

The frame trials in Verilog, co-simulated with the model on 220,000 random events with no difference:

```verilog
// per trial, LAST = length - 1; clear on start-over, or when the unit or the idle level changes
wire       at_end = running && strobe && bits == LAST;
wire       good   = level == idle;
wire [3:0] next   = (streak == 4'hF) ? 4'hF : streak + 4'd1;
always @(posedge clk)
  if (clear) begin running <= 0; bits <= 0; streak <= 0; longest <= 0; end
  else begin
    if (at_end) begin
      running <= 0;  bits <= 0;  streak <= good ? next : 4'd0;
      if (good && next > longest) longest <= next;
    end else if (running && strobe) bits <= bits + 4'd1;
    if (edge_a && (!running || at_end) && level != idle) begin running <= 1; bits <= 0; end
  end
// frame_length: the largest `longest` that is at least 12, the shortest length on a tie; else 0
```

Also recorded, wherever they fall: a low pulse of an NEC leader's length, and a 1-Wire reset followed by a presence
pulse. A low of 240 to 440 us rules 1-Wire out: it never has one, and a UART's runs of zeros do. It also needs a low under 15 us, which 1-Wire's bits have.

## 3. Signature format

A 16-bit feature word and a list of `(mask, value, program)` entries, tried in order:

```
match  <=>  ((features ^ value) & mask) == 0
```

One 16-bit compare, reused once per entry. A feature outside `mask` is "don't care". The entries are ROM; a few
host-writable ones could be added in front of them without changing anything else.

| Bit | Feature | Meaning |
|----:|---------|---------|
| 0 | `CLOCKED` | one input is a clock |
| 1 | `IDLE_DATA` | the only signal idles high |
| 2 | `IDLE_CLOCK` | the clock idles high |
| 3 | `CHANGES_HIGH` | data changes while the clock is high |
| 4 | `CHANGES_LOW` | data changes while the clock is low |
| 5 | `ON_GRID` | pulses are whole numbers of units |
| 6 | `LOW_LE9` | no low pulse over 9 units |
| 7 | `FRAME10` | frames of 10 units (12 good in a row) |
| 8 | `LEAD_NEC` | a low of 8 to 10 ms |
| 9 | `LEAD_1WIRE` | a low of 440 to 960 us |
| 10 | `PRESENCE` | then high 10 to 70 us, low 60 to 240 us |
| 11 | `CAN_RATE` | unit within 3 % of 1 / (125k, 250k, 500k, 1M) |
| 12 | `UART_RATE` | unit within 3 % of a standard baud, 1200 to 1M |
| 13 | `CAN_SHAPE` | a burst of 30+ units in which no level lasts over 5 (bit stuffing) |
| 14 | `LINE_CODED` | the level that is **not** idle never lasts over 2 units (Manchester and the like) |
| 15 | `NINE_BITS` | every burst is 9 clocks per byte (plus START and STOP) |

| Signature | Must be 1 | Must be 0 | Loads |
|-----------|-----------|-----------|-------|
| NEC infrared | 8 | 0 | nothing (named only) |
| 1-Wire | 9, 10 | 0, 5 | nothing (named only) |
| I2C | 0, 2, 3, 4, 15 | | `clocked_rx9` |
| SPI mode 0 | 0, 4 | 2, 3, 15 | `clocked_rx` |
| SPI mode 1 | 0, 3 | 2, 4, 15 | `clocked_rx`, falling edge |
| SPI mode 2 | 0, 2, 3 | 4, 15 | `clocked_rx`, falling edge |
| SPI mode 3 | 0, 2, 4 | 3, 15 | `clocked_rx` |
| CAN | 1, 5, 11, 13 | 0, 14 | `can_frame_rx_var` |
| UART | 1, 5, 6, 7, 12 | 0, 14 | `uart_rx` |

## 4. Protocols nobody has defined

Two generic receivers cover a signal that matches nothing:

| Structure found | Template | Filled with |
|-----------------|----------|-------------|
| a clock, and data that changes in only one half of it | `clocked_rx`: sample one edge of B, push every 8 bits (`sw/model/templates/`) | which input is the clock, the edge after which data holds still |
| no clock, pulses on a grid, frames of 7 to 10 units (12 good in a row) | `uart_rx`: start bit, sample each bit time | bit time, idle level, data bits = length - 2 |

The host is told only one thing about how sure the chip is: **known** (a signature matched) or **inferred**.

**What a passive listener cannot know:**

* bit order (the first bit received is the top bit of a clocked byte);
* whether bits are inverted, and whether the last data bit is a parity bit (7 data + parity looks like 8 data);
* where words start on a clock that never pauses, and word sizes that are not 8 (a 24-bit word arrives as 3 bytes);
* how to frame **a single byte repeated** without pauses: it looks the same from several alignments. Of 600 such runs,
  about half were reported unknown, a quarter right, and 19 % got a wrong framing flagged inferred (2 flagged known).
* what any byte means, checksums, which side is talking, and **what to reply**.

It can also be plainly wrong: a match says the timing fits, not that the sender is that protocol. A clocked protocol with
its own framing but SPI's timing is reported as SPI.

**Optional calibration byte.** If the user's sender can send `0x01` first, two compares and two flip-flops settle the bit
order: it arrives as is, or mirrored, or calibration failed (`calibrate()` in the model). Cheap enough to include. It
settles nothing about meaning or replies, and nothing depends on it.

## 5. Reporting, and bytes with no host

Proposed for the RTL (pin and register numbers are suggestions):

* `P4` high at reset starts detection. A host can also start it, or stay in charge as today.
* `P2` = transmit enable (section 6); `P3` = the next byte received is the calibration byte.
* `P6` = a program is loaded and running; `P7` = it was a signature match; `P8` = bytes were lost (sticky).
* Registers for a host, if there is one (numbers as in the RTL being written; `sw/host/protoemu.py` follows them):

  | Address | Access | Content |
  |---------|--------|---------|
  | `0x28` | RW | write bit 0: 1 start, 0 stop. Read: bit 0 on, 1 loaded, 2 known, 3 bytes lost, 4 transmit allowed |
  | `0x29` | R | matched signature, counted from 0 in the order of the table in section 3 |
  | `0x2A`, `0x2B` | R | the features, low byte first |
  | `0x2C` to `0x2E` | R | the bit time in clocks, low byte first (20 bits) |
  | `0x2F` | R | frame length in bit times, 0 for none |

  **Confidence:** loaded and known = a signature matched; loaded and not known = **inferred**; known and not loaded =
  recognized but not receivable (it keeps listening). While the detector loads an engine, host reads return other
  registers, so read the report until two passes agree.
* **Received bytes go out on a UART, `P5`, 115200 8N1:** engine 1 is loaded with `uart_tx` and a byte mover pops engine
  0's RX FIFO into engine 1's TX FIFO. No host is involved. A source faster than 115200 overflows the 8-byte FIFOs on
  anything long, which `P8` shows. A FIFO sends each byte as `uart_tx` does, so for a detected UART the mover should
  reverse the bits (`uart_rx` delivers them mirrored); this is wiring.
* For frames shorter than 8 data bits, the word is in the **low bits** and the bits above it are left over from the
  previous word. The mover should mask them.

## 6. Sending: off unless every safeguard holds

| # | Safeguard | How it is enforced |
|---|-----------|--------------------|
| 1 | A stored signature matched; never an inferred protocol | the gate takes the loader's `known` flag |
| 2 | The same result over 31 frames in a row | a 5-bit count; one frame that disagrees, or a much shorter pulse, clears it |
| 3 | The user set the transmit-enable pin | `P2` high, **and seen low since reset**, so a switch left on does nothing; low stops at once |
| 4 | Pull low only | in automatic mode the pad's output is tied 0 and its enable is ANDed with the gate |

Without all four, the chip is receive-only: the output enables are 0. The model is `TxGate`, `load_tx()` and `pad()`.

Only three signatures can ever send. **UART** (`uart_tx`), on the **second** pin: a UART sender drives its own wire both
ways, so pulling that wire would fight it. **I2C** (`i2c_master_arb`) and **CAN** (`can_frame_tx`), on the shared wires.
SPI is left out (the reply wire is not one of the two observed, and there is no matching role), and NEC and 1-Wire have no
program.

What the gate checks per frame: UART, a good stop bit and every pulse on the bit grid; I2C, 9 clocks per byte at the same
clock rate; CAN, a burst that obeys bit stuffing. For CAN the RTL should count the receiver's **CRC-good** frames instead,
which is stronger than what the model does.

What this does **not** protect against:

* Open drain needs a pull-up, and only avoids fights on wires where nobody drives high. Safeguard 4 cannot see how the
  other side drives.
* "Known" means the timing fits, not that the guess is right.
* The gate watches, it does not know **what** to send; the bytes still come from a host or another source.
* Nothing is judged while the chip itself is sending.
* `i2c_master_arb` starts as soon as it has a byte. The RTL should also wait for an idle bus before it lets a frame start.

## 7. Limits

* A stream with **no idle time at all** is identified but its bytes are not passed on: the receiver is enabled only after
  10 bit times of quiet, so that it starts on a word boundary.
* 1 Mbit/s CAN and UART are recognized but **not loaded**: the receivers use 8 ticks a bit and 60 MHz gives 7.5 clocks
  a tick. A 4-tick variant of each would fix it. The same happens at any rate the tick period misses by over 3 %. At
  460800 baud the margin is thin: a measurement error of 1 % can tip the settings over.
* The generic clocked receiver needs a half period of 8 clocks or more (checked on the RTL up to 3.75 MHz).
* The report pin `P7` means known **and** loaded; bit 2 of register `0x28` means known only.
* Frames of 11 units and more (8 data bits with parity, 9 data bits) are not received.
* NEC and 1-Wire are only named: the detector's ROM has no receiver for them. Both need pulse widths, not bit sampling
  (`nec_tx` and `onewire_master` in `programs/` transmit).
* USB, WS2812, Manchester and anything using more than two wires are not recognized.
* **Spikes of 4 clocks or more** (67 ns) get through the filter, and about one such spike per 25 edges is enough for
  "unknown" on most traffic. A longer filter would cost the fastest signals.
* **Edge jitter** of 5 % of a bit is harmless; at 15 % nothing is identified.
* Short captures are mostly "unknown": a UART needs 12 good frames, and I2C a whole transaction after the first.

## 7a. How often it is right

`python sw/model/stress.py` makes 12,000 random cases (12 kinds of traffic, 10 conditions, 100 each; synthetic
waveforms) and scores each. **Right**: correct, with settings that would receive it. **Unknown**: nothing loaded, nothing
claimed. **Guess**: wrong, but flagged inferred. **Wrong-known**: flagged known and wrong. Like the chip, a case keeps
making attempts, with the two filters in turn, for as long as its traffic lasts.

| Condition | right | unknown | guess | wrong-known |
|-----------|------:|--------:|------:|------------:|
| clean | 98.8 | 1.0 | 0.1 | 0.1 |
| jitter 5 % of a bit | 98.8 | 0.5 | 0.2 | 0.4 |
| jitter 15 % | 57.3 | 42.7 | 0.0 | 0.0 |
| listening starts mid-message | 90.3 | 9.4 | 0.1 | 0.2 |
| spikes of 1 to 3 clocks | 99.2 | 0.7 | 0.1 | 0.0 |
| spikes of 6 to 60 clocks | 82.2 | 17.0 | 0.5 | 0.2 |
| sender stops after about 24 edges | 52.6 | 47.3 | 0.0 | 0.1 |
| about 60 edges | 61.7 | 38.2 | 0.2 | 0.0 |
| about 150 edges | 94.2 | 5.8 | 0.0 | 0.0 |
| sender never pauses | 98.8 | 0.8 | 0.5 | 0.0 |
| **all** | **83.4** | **16.3** | **0.17** | **0.10** |

(Percent. Part of "right" is correctly saying nothing for noise, Manchester and 8E1.) The first five rows and the last
are 97.2 % right together. The wrong-known cases left are mostly a serial signal whose bit time was measured a few per
cent off.

**On the Verilog.** `python sw/model/stress_rtl.py` runs the same cases on `src/` in Icarus and scores them the same
way. It takes about 15 s a case, so only a sample is run. A second, nastier set and what it found:
[verification.md](verification.md), section 4a.

## 8. Cost

The detector's size has not been measured by itself in the hardened design. The whole chip, detector included, used
52 % of the 8x4 core at commit `f7bdec4`.

## 9. What to prove formally

1. **Listen only:** unless all four safeguards of section 6 hold, no output enable of `P11` or `P12` is set, and in
   automatic mode their output value is always 0. Dropping `P2` clears the enables in the same clock or the next.
2. **Safe loading:** the loader writes the table only while that engine is disabled, writes exactly the ROM program's
   words in range, and enables only after the last one.
3. **Honest flag:** `known` is set only if the loaded entry satisfies the masked compare.
4. **No wrap:** every measuring counter saturates.
5. **Non-interference:** with detection off, the table port, pins and FIFOs behave exactly as without the block.
6. **Ends:** after the decision condition, `loaded` or "listening again" follows within a bounded number of clocks.
7. **Gate:** the count is below 31 after any disagreeing frame; the enable pin must have been seen low.
8. **Byte mover:** every popped byte is pushed once, in order, or the lost flag is set.

And in simulation, the RTL against the model on the same waveforms: the same features, result and parameters.

## 10. What has been checked

* The model's tests: every signature, made-up asynchronous and clocked protocols, noise, and that runs of clocks give the
  same state as single clocks.
* Random traffic with noise, jitter, baud error, short captures and made-up protocols: section 7a.
* In Icarus, the model's choice loaded into the **real RTL** then received the right bytes: UART, four made-up
  asynchronous protocols, SPI modes 0 to 3, I2C with the wires either way round, and CAN 500k. This used the host SPI
  port to do the loading.
* The RTL against the model, clock by clock, in the random whole-chip test (`python test/run_random.py`).
* Formal proofs of the controller, the measurement and the transmit gate: [verification.md](verification.md).

## 11. The RTL

| Pin | Chip pad | Use while the detector is on | Drives? |
|-----|----------|------------------------------|---------|
| `P11`, `P12` | `uio[0]`, `uio[1]` | the observed bus: inputs A and B | only through the gate of section 6 |
| `P2` | `ui[5]` | transmit enable | input |
| `P3` | `ui[6]` | the next byte received is the calibration byte 0x01 | input |
| `P4` | `ui[7]` | high as reset is released: start detecting | input |
| `P5` | `uo[2]` | received bytes, UART 115200 8N1 | **yes, without the enable pin** |
| `P6`, `P7`, `P8` | `uo[3]` to `uo[5]` | loaded, known, bytes lost | **yes, without the enable pin** |

**Do not wire `P5` to `P8` to the unknown device.** The safety rule covers driving the observed bus (`P11`, `P12`) only.
The chip's own report pins always drive.

Registers: `0x28` write bit 0 = 1 start, 0 stop; read bit 0 on, 1 loaded, 2 known, 3 bytes lost, 4 transmit gate open.
`0x29` matched signature, `0x2A`/`0x2B` features, `0x2C` to `0x2E` bit time in clocks, `0x2F` frame length. The host's
writes are dropped while the detector is loading (about 700 clocks); a write to `0x28` always gets through, and reads
return the register asked for. The loader leaves `SEL` at 0. Stopping the detector hands `P11` and `P12` back to the
host, with no gate, and leaves the engines as they are (partly loaded if stopped during a load): disable them first.

The detector and the host share the engines' FIFOs. While bytes are passed to `P5`, a host read of engine 0's `RX_DATA`
takes some of them, and a host write to engine 1 can be lost. Writing an engine's `CTRL` or table stops the passing.

**Sending.** The chip does not hold the transmit programs. A host loads one (`load_tx()` in the model) into an engine,
waits for bit 4 of `AUTO`, then queues bytes. Loading an engine stops the bytes being passed to `P5`. What the gate adds
to the model:

* Each pad is allowed separately: UART `P12` only, CAN `P11` only, I2C both.
* The count of good frames is cleared by 17 ms of silence: the sender may have been unplugged. A bus that talks in
  short, rare bursts may therefore never be confirmed.
* It opens only after the bus has been quiet for 10 bit times (I2C: 4 half periods) with no engine asking to pull. An
  engine that was started while the gate was shut may therefore have to finish its byte first.
* On I2C and CAN, frames are not judged from our first pull until the bus is quiet again.
* For CAN it counts bursts that obey bit stuffing, like the model, **not** CRC-good frames yet (section 6).

For a clocked bus the receiver is enabled once the clock has rested, and the data line has held still, for 4 half
periods.

**Formal.** A proof of `tx_gate.v` for any inputs (`formal/tx_gate`): the pads never drive high; they pull only on the matched protocol's
pads, only when an engine asks, only while the frames are confirmed and `P2` is high, only if `P2` has been low since
reset and the bus has been quiet; with the detector off the block is transparent. The controller and the measurement
have their own proofs ([verification.md](verification.md)).

**Cost (measured, Yosys 0.72 `synth`, generic cells).** The whole chip is 21,126 cells, against 14,353 without the
detector: about 57 % of the 8x4 core if scaled by the last hardening run without it, against a placement target of
60 %. That is an estimate, not a hardening result.
