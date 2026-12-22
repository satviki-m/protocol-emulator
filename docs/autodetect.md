# On-chip protocol detection

Design proposal; **no RTL yet**. The reference model is [`sw/model/autodetect.py`](../sw/model/autodetect.py), tested by
`sw/tests/test_autodetect.py`. The chip listens to a signal it knows nothing about, sets an engine up to receive it, and
passes the bytes on, with no host.

## 1. What happens

1. **Listen** on two dedicated inputs, A = `P0` and B = `P1` (after the usual synchronizers and glitch filter).
2. **Measure.** Counters and timers only; no sample buffer, no divider, no multiplier.
3. **Decide** after 200 edges, or after 17 ms of silence following at least 8.
4. **Match** the measurements against stored signatures. A match is a **known** protocol.
5. Else **infer** a way to receive it: a generic template filled with the measured parameters.
6. Else **unknown**: clear and listen again.
7. **Load** the program from ROM into engine 0 through the table write port, set its tick period and pins, and enable it
   **once both inputs have been idle** for 10 units (clocked: 4 half periods), so that it starts on a word boundary.

The engine gets no output pin, so detection never drives the signal it listens to. Traffic used for learning is not
received: the first bytes are lost.

## 2. Measurements

Per input: the idle level (its level when listening starts, so **start on an idle line**), the present pulse width, the
shortest pulse, how many pulses were neither that half period nor a gap, edges seen while the other input was high and
while it was low, and whether every burst of edges between gaps was a whole number of bytes.

An input is a **clock** if it has 16 or more edges and every pulse is its half period (within 50 %) or a gap (4 or more
half periods). The other input is then data.

With no clock, input A is measured in **units** (the bit time):

* The unit starts as the shortest of the first 12 pulses. A much shorter one later restarts the measurement. Noise
  pushes a minimum down, so it is then refined to the average of each 8 single-unit pulses (add and shift).
* Each pulse is counted in whole units, rounding; a remainder over a quarter unit counts as "off the grid".
* **Frame trials** run side by side for frame lengths 7 to 12: after a pause, each takes an edge leaving idle as a start
  bit and checks that the line is idle in the middle of the last bit. The shortest length that never failed, over 4 or
  more frames, is the frame length.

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
| 1 | `IDLE_DATA` | data (or the only signal) idles high |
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
| I2C | 0, 1, 2, 3, 4, 15 | | `clocked_rx9` |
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
* what any byte means, checksums, which side is talking, and **what to reply**. The chip does not reply.

It can also be plainly wrong: a match says the timing fits, not that the sender is that protocol. A clocked protocol with
its own framing but SPI's timing is reported as SPI.

**Calibration bytes** help if the sender can be asked to send known ones. `0x55` gives the bit time cleanly, `0x00` the
longest low (so the frame length), and any byte that differs from its mirror image, such as `0x01`, the bit order. The
model's `bit_order()` does the last as a compare; meaning and replies are still not settled. Doing it on the chip is not
in this proposal.

## 5. Reporting, and bytes with no host

Proposed for the RTL (pin and register numbers are suggestions):

* `P4` high at reset starts detection. A host can also start it, or stay in charge as today.
* `P6` = a program is loaded and running; `P7` = it was a signature match; `P8` = bytes were lost (sticky).
* Registers for a host, if there is one: matched entry, known flag, the 16 features, unit (20 bits), frame length.
* **Received bytes go out on a UART, `P5`, 115200 8N1:** engine 1 is loaded with `uart_tx` and a byte mover pops engine
  0's RX FIFO into engine 1's TX FIFO. No host is involved. A source faster than 115200 overflows the 8-byte FIFOs on
  anything long, which `P8` shows. A FIFO sends each byte as `uart_tx` does, so for a detected UART the mover should
  reverse the bits (`uart_rx` delivers them mirrored); this is wiring.
* For frames shorter than 8 data bits, the word is in the **low bits** and the bits above it are left over from the
  previous word. The mover should mask them.

## 6. Limits

* 1 Mbit/s CAN and UART are recognized but **not loaded**: the receivers use 8 ticks a bit and 60 MHz gives 7.5 clocks
  a tick. A 4-tick variant of each would fix it. The same happens at any rate the tick period misses by over 3 %.
* The generic clocked receiver needs a half period of 8 clocks or more (checked on the RTL up to 3.75 MHz).
* Frames of 11 units and more (8 data bits with parity, 9 data bits) come out as unknown.
* NEC and 1-Wire have no program on this chip; they are only named. Both need pulse widths, not bit sampling.
* USB, WS2812, Manchester and anything using more than two wires are not recognized.
* The model starts from clean, synchronized inputs. Noise, ringing and starting mid-message are untested.

## 7. Size estimate

Not synthesized; rough, from the registers in the model.

| Block | Flip-flops | Notes |
|-------|-----------:|-------|
| Two input measurement sets | ~160 | four 20-bit registers, the rest small counters |
| Unit, frame and lead-pulse state | ~130 | |
| Six frame trials | ~170 | each has its own 20-bit timer; running them one after another saves ~140 and listens longer |
| Loader and report registers | ~60 | |

About **500 flip-flops and 2,000 to 3,000 cells** with the adders and comparators, against about 11,000 generic cells
for today's two engines and a budget of about 20,000.

ROM: `uart_rx` 7 states, `clocked_rx` 6, `clocked_rx9` 9, `can_frame_rx_var` 13, plus `uart_tx` for the output, about
40 words of 51 bits, **~2 kbit**, plus CAN's CRC settings and the baud windows (two 20-bit constants for each of 16
rates). As constant logic, perhaps 1,000 cells. Falling-edge and idle-low variants swap a condition code at load time, so
they cost no ROM.

## 8. What to prove formally

1. **Listen only:** during and after detection, the loaded engine drives no input of the detector (`pin_line`, `pin_sck`
   and `pin_cs` are "none").
2. **Safe loading:** the loader writes the table only while that engine is disabled, writes exactly the ROM program's
   words in range, and enables only after the last one.
3. **Honest flag:** `known` is set only if the loaded entry satisfies the masked compare.
4. **No wrap:** every measuring counter saturates.
5. **Non-interference:** with detection off, the table port, pins and FIFOs behave exactly as without the block.
6. **Ends:** after the decision condition, `loaded` or "listening again" follows within a bounded number of clocks.
7. **Byte mover:** every popped byte is pushed once, in order, or the lost flag is set.

And in simulation, the RTL against the model on the same waveforms: the same features, result and parameters.

## 9. What has been checked

* The model's tests: every signature, made-up asynchronous and clocked protocols, noise, and that runs of clocks give the
  same state as single clocks.
* Random settings, 600 runs each: CAN, SPI and I2C always right; made-up asynchronous protocols 599 (one read as
  1-Wire); UART 580, the other 20 at 460800 with a sender 1.5 % slow, where the tick period rounds to just over 3 %.
* In Icarus, the model's choice loaded into the **real RTL** then received the right bytes: UART, four made-up
  asynchronous protocols, SPI modes 0 to 3, I2C with the wires either way round, and CAN 500k. This used the host SPI
  port to do the loading; the loader block itself does not exist.
