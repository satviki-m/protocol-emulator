# On-chip protocol detection

**Status: planned.** Nothing here is in the chip on this branch. Unfinished RTL exists on `wip/detector-rtl`; it follows an
earlier version of this design, has no transmit gate, and has not passed hardening. It receives; it can be allowed to send only as section 6 describes. The reference model is [`sw/model/autodetect.py`](../sw/model/autodetect.py), tested by
`sw/tests/test_autodetect.py`. The chip listens to a signal it knows nothing about, sets an engine up to receive it, and
passes the bytes on, with no host.

## 1. What happens

1. **Listen** on two bidirectional pins, A = `P11` and B = `P12` (after the usual synchronizers and glitch filter). They
   are inputs; bidirectional so that an allowed reply can use the same wire.
2. **Measure.** Counters and timers only; no sample buffer, no divider, no multiplier.
3. **Decide** after 500 edges, or after 17 ms of silence following at least 8.
4. **Match** the measurements against stored signatures. A match is a **known** protocol.
5. Else **infer** a way to receive it: a generic template filled with the measured parameters.
6. Else **unknown**: clear and listen again.
7. **Load** the program from ROM into engine 0 through the table write port, set its tick period and pins, and enable it
   **once both inputs have been idle** for 10 units (clocked: 4 half periods), so that it starts on a word boundary.

The engine gets no output pin, so detection never drives the signal it listens to. Traffic used for learning is not
received: the first bytes are lost.

## 2. Measurements

Listening may start in the middle of a message. Per input: the idle level (that of the latest gap, or of the latest
pause on a single signal; high until one is seen), the present pulse width, the shortest pulse, how many pulses were neither that half period nor a gap, edges seen while the other input was high and
while it was low, and whether every burst of edges between gaps was a whole number of bytes (the burst before the first gap is not counted).

An input is a **clock** if it has 16 or more edges and every pulse is its half period (within 50 %) or a gap (4 or more
half periods). The other input is then data.

With no clock, input A is measured in **units** (the bit time):

* The unit starts as the shortest of the first 12 pulses. A much shorter one later restarts the measurement. Noise
  pushes a minimum down, so it is then refined to the average of each 8 single-unit pulses (add and shift).
* Each pulse is counted in whole units, rounding; a remainder over a quarter unit counts as "off the grid".
* **Frame trials** run side by side for frame lengths 7 to 12: each takes an edge leaving idle as a start bit and checks
  that the line is idle in the middle of the last bit. A failed frame just tries the next edge, so a trial finds its own
  alignment in traffic that never pauses. The length with the longest unbroken run of good frames (at least 4, the
  shortest on a tie) is the frame length.

Also recorded: the first low pulse, the high after it and the second low (1-Wire reset and presence, NEC leader).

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
| 7 | `FRAME10` | frames of 10 units |
| 8 | `LEAD_NEC` | first low is 8 to 10 ms |
| 9 | `LEAD_1WIRE` | first low is 440 to 960 us |
| 10 | `PRESENCE` | then high 10 to 70 us, low 60 to 240 us |
| 11 | `CAN_RATE` | unit within 3 % of 1 / (125k, 250k, 500k, 1M) |
| 12 | `UART_RATE` | unit within 3 % of a standard baud, 1200 to 1M |
| 13 | `CAN_SHAPE` | a burst of 30+ units in which no level lasts over 5 (bit stuffing) |
| 14 | `LINE_CODED` | no level ever lasts over 2 units (Manchester and the like) |
| 15 | `NINE_BITS` | every burst is 9 clocks per byte (plus START and STOP) |

| Signature | Must be 1 | Must be 0 | Loads |
|-----------|-----------|-----------|-------|
| NEC infrared | 8 | 0 | nothing (named only) |
| 1-Wire | 9, 10 | 0 | nothing (named only) |
| I2C | 0, 2, 3, 4, 15 | | `clocked_rx9` |
| SPI mode 0 | 0, 4 | 2, 3, 15 | `clocked_rx` |
| SPI mode 1 | 0, 3 | 2, 4, 15 | `clocked_rx`, falling edge |
| SPI mode 2 | 0, 2, 3 | 4, 15 | `clocked_rx`, falling edge |
| SPI mode 3 | 0, 2, 4 | 3, 15 | `clocked_rx` |
| CAN | 1, 5, 11, 13 | 0 | `can_frame_rx_var` |
| UART | 1, 5, 6, 7, 12 | 0, 14 | `uart_rx` |

## 4. Protocols nobody has defined

Two generic receivers cover a signal that matches nothing:

| Structure found | Template | Filled with |
|-----------------|----------|-------------|
| a clock | `clocked_rx`: sample one edge of B, push every 8 bits (`sw/model/templates/`) | which input is the clock, the edge after which data holds still |
| no clock, pulses on a grid, frames of 7 to 10 units | `uart_rx`: start bit, sample each bit time | bit time, idle level, data bits = length - 2 |

The host is told only one thing about how sure the chip is: **known** (a signature matched) or **inferred**.

**What a passive listener cannot know:**

* bit order (the first bit received is the top bit of a clocked byte);
* whether bits are inverted, and whether the last data bit is a parity bit (7 data + parity looks like 8 data);
* where words start on a clock that never pauses, and word sizes that are not 8 (a 24-bit word arrives as 3 bytes);
* how to frame **a single byte repeated** without pauses: it looks the same from several alignments. About half such runs
  got a wrong framing, always flagged inferred, never known.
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
* Registers for a host, if there is one: matched entry, known flag, the 16 features, unit (20 bits), frame length.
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

* 1 Mbit/s CAN and UART are recognized but **not loaded**: the receivers use 8 ticks a bit and 60 MHz gives 7.5 clocks
  a tick. A 4-tick variant of each would fix it. The same happens at any rate the tick period misses by over 3 %.
* The generic clocked receiver needs a half period of 8 clocks or more (checked on the RTL up to 3.75 MHz).
* Frames of 11 units and more (8 data bits with parity, 9 data bits) come out as unknown.
* NEC and 1-Wire have no program on this chip; they are only named. Both need pulse widths, not bit sampling.
* USB, WS2812, Manchester and anything using more than two wires are not recognized.
* The model starts from clean, synchronized inputs. Noise and ringing are untested.

## 8. Cost of the any-traffic path, feature by feature

Estimated by hand from the model's registers; **nothing is synthesized**. Confidence is in the estimate and in the
feature working on real signals.

| Feature | Flip-flops | Cells | Confidence | Proposal |
|---------|-----------:|------:|------------|----------|
| Idle level from pauses and gaps | 3 | 30 | high | keep |
| Which input is the clock | 105 | 400 | high | keep |
| Sampling edge (data changes while high or low) | 32 | 100 | high | keep |
| 8 or 9 clocks per byte | 22 | 80 | medium: needs gaps | keep |
| Bit time (minimum, then average of 8) | 72 | 450 | medium: noise | keep |
| Grid, run lengths, line code | 31 | 150 | medium | keep |
| **Frame length, six trials with resync** | **210** | **900** | medium | cheaper, see below |
| Known baud and CAN rate windows | 0 | 300 | high | keep |
| Signature match | 4 | 200 | high | keep |
| NEC and 1-Wire naming | 26 | 200 | high | first to drop: nothing is loaded |
| Loader and program ROM | 60 | 1200 | low: no RTL | keep |
| Transmit gate | 27 | 250 | medium | keep |
| Calibration byte | 2 | 30 | high | keep |
| Reporting and byte mover | 30 | 150 | medium | keep |
| **Total** | **~620** | **~4400** | | |

Today's two engines are about 13,000 generic cells against a budget of about 20,000. The unfinished RTL (without the
transmit gate, but with a pulse timer) adds about **7,900 cells**, well above this estimate: it needs shrinking first.

Savings, neither modelled yet: clock the six frame trials from one shared tick of an eighth of a unit, so each needs a
3-bit phase instead of a 20-bit timer (about -100 flip-flops, -400 cells, sampling within 1/8 bit); drop the NEC and
1-Wire naming (-26, -200).

Too costly or impossible from traffic alone, so left to calibration or reported unknown: bit order (calibration byte),
parity versus a data bit (reported as data), word boundaries on a clock with no gaps (unknown), one repeated byte
(flagged inferred), frames of 11 units or more (unknown).

ROM: `uart_rx` 7 states, `clocked_rx` 6, `clocked_rx9` 9, `can_frame_rx_var` 13, plus `uart_tx` for the output, about
40 words of 51 bits, **~2 kbit**, plus CAN's CRC settings and the baud windows (two 20-bit constants for each of 16
rates). As constant logic, perhaps 1,000 cells. Falling-edge and idle-low variants swap a condition code at load time, so
they cost no ROM.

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
* Any traffic, 200 random runs each, started at the beginning and also in the middle: UART with pauses, back to back and
  ASCII, I2C, SPI and CAN all right; made-up asynchronous protocols all right from the start and 198 from the middle. UART
  repeating one byte is the exception (about 100 wrong, flagged inferred, and 45 unknown).
* Random settings, 600 runs each: CAN, SPI and I2C always right; made-up asynchronous protocols 599 (one read as
  1-Wire); UART 582, the other 18 at 460800 with a sender 1.5 % slow, where the tick period rounds to just over 3 %.
* In Icarus, the model's choice loaded into the **real RTL** then received the right bytes: UART, four made-up
  asynchronous protocols, SPI modes 0 to 3, I2C with the wires either way round, and CAN 500k. This used the host SPI
  port to do the loading.
* The unfinished detector RTL, against the first version of the model: the same features, result, program, table and
  settings on 13 written and 60 random waveforms, and UART bytes in on the pin came out of `P5` with no host.
* Also on the RTL: the three transmit programs put the right bytes on open-drain wires, never driving one high. The
  transmit gate and the pad rule exist in the model only.
