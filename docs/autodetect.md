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
4. **Match** the measurements against stored signatures. A match is only a candidate (`matched`).
5. Else **infer** a way to receive it: a generic template filled with the measured parameters.
6. Else **unknown**: clear and listen again.
7. **Load** the program from ROM into engine 0 through the table write port, set its tick period and pins, and enable it
   **once both inputs have been idle** for 10 units (clocked: 4 half periods), so that it starts on a word boundary.

8. **Check.** While the receiver runs, every frame is judged by the rules of the protocol that was named. After enough good
   ones in a row the protocol is **known**; the first bad one takes that back; 15 bad ones without becoming known in between,
   and it listens again.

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
pulse. Four more, for the protocols that are only named:

* **WS2812:** 20 or more cells (a high pulse and the low after it) of 60 to 90 clocks, high for 10 to 66 of them, short
  and long ones both seen, and no cell that breaks this. A low of 600 clocks or more is a pause, not a cell.
* **USB low-speed:** the two wires are opposite, swap 24 times or more, are at most once both high, were both low for 60 to
  100 clocks (the end of a packet), and the unit is 38 to 42 clocks.
* **Manchester:** the level that is not idle lasts 1 or 2 units, the idle one too except in pauses. And the order is right:
  Manchester has an edge in the middle of every bit, and a 2-unit pulse goes from one middle to the next, so the number of
  1-unit pulses between two 2-unit ones is always **even**. It must have been 2, 4, 6 ... at least 3 times and never odd. Noise
  gives an odd number about every second time.
* **PS/2:** every burst is 11 clock pulses.

And for UARTs a **break**, as LIN and DMX512 send it: the line held low for **12 units or more**. A frame that is one long low
from its start bit past its stop bit is judged when the low ends: a shorter one is a bad frame, a break is neither good nor bad.

A low of 240 to 440 us rules 1-Wire out: it never has one, and a UART's runs of zeros do. It also needs a low under 15 us, which 1-Wire's bits have.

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
| 7 | `FRAME10` | frames of 10 units (12 good in a row), or of 11 whose last data bit is always the right parity bit |
| 8 | `LEAD_NEC` | a low of 8 to 10 ms |
| 9 | `LEAD_1WIRE` | a low of 440 to 960 us |
| 10 | `PRESENCE` | then high 10 to 70 us, low 60 to 240 us |
| 11 | `CAN_RATE` | unit within 3 % of 1 / (125k, 250k, 500k, 1M) |
| 12 | `UART_RATE` | unit within 3 % of a standard baud, 1200 to 1M |
| 13 | `CAN_SHAPE` | a burst of 30+ units in which no level lasts over 5 (bit stuffing) |
| 14 | `LINE_CODED` | the level that is **not** idle never lasts over 2 units (Manchester and the like) |
| 15 | `NINE_BITS` | every burst is 9 clocks per byte (plus START and STOP) |

Five of these bits mean nothing without a clock, or nothing with one. There they say something else, so the word stays at 16:

| Bit | `CLOCKED` | Feature | Meaning |
|----:|:---------:|---------|---------|
| 2 | 0 | `PULSE_CELLS` | WS2812 cells |
| 3 | 0 | `RUNS_1_2` | pulses of 1 and 2 units in the order Manchester has, and no frames |
| 4 | 0 | `TWO_WIRE` | USB low-speed on the two wires |
| 15 | 0 | `BREAK` | a break was seen while measuring |
| 13 | 1 | `ELEVEN_BITS` | every burst is 11 clock pulses |

| Signature | Must be 1 | Must be 0 | Loads |
|-----------|-----------|-----------|-------|
| NEC infrared | 8 | 0 | nothing (named only) |
| 1-Wire | 9, 10 | 0, 2, 4, 5, 8 | nothing (named only) |
| I2C | 0, 2, 3, 4, 15 | | `clocked_rx9` |
| SPI mode 0 | 0, 4 | 2, 3, 15 | `clocked_rx` |
| SPI mode 1 | 0, 3 | 2, 4, 15 | `clocked_rx`, falling edge |
| SPI mode 2 | 0, 2, 3 | 4, 13, 15 | `clocked_rx`, falling edge |
| SPI mode 3 | 0, 2, 4 | 3, 15 | `clocked_rx` |
| CAN | 1, 5, 11, 13 | 0, 2, 4, 7, 8, 14 | `can_frame_rx_var` |
| UART | 1, 5, 6, 7, 12 | 0, 8, 14 | `uart_rx`, or `uart_rx_parity` for frames of 11 |
| PS/2 | 0, 2, 3, 13 | 4, 15 | nothing (named only) |
| WS2812 | 2 | 0, 4, 7, 8 | nothing (named only) |
| USB low-speed | 4 | 0, 7, 8 | nothing (named only) |
| Manchester | 3, 5, 14 | 0, 2, 4, 7, 8 | nothing (named only) |

**MIDI, LIN and DMX512 are a UART** on the wire, so the chip finds, receives and checks them as one. What sets them apart is the
bit rate and the breaks, and the chip reports both; the host software turns them into a hint (`kind` in
`sw/host/protoemu.py`, `full_name()` in the model): 31250 baud and no break is MIDI, 250000 with breaks DMX512, 20 kbit/s
or less with breaks LIN. It is a hint because any other UART may do the same. A host is needed for it, and a break can come after the decision, so read the
report again later.

## 4. Protocols nobody has defined

Two generic receivers cover a signal that matches nothing:

| Structure found | Template | Filled with |
|-----------------|----------|-------------|
| a clock, and data that changes in only one half of it | `clocked_rx`: sample one edge of B, push every 8 bits (`sw/model/templates/`) | which input is the clock, the edge after which data holds still |
| no clock, pulses on a grid, frames of 7 to 10 units (12 good in a row) | `uart_rx`: start bit, sample each bit time | bit time, idle level, data bits = length - 2 |

The host is told how sure the chip is: **known**, **matched** (named, but not checked yet) or **inferred**.

**What a passive listener cannot know:**

* bit order (the first bit received is the top bit of a clocked byte);
* whether bits are inverted, and whether the last data bit is a parity bit (7 data + parity looks like 8 data);
* where words start on a clock that never pauses, and word sizes that are not 8 (a 24-bit word arrives as 3 bytes);
* how to frame **a single byte repeated** without pauses: it looks the same from several alignments. Of 600 such runs,
  about half were reported unknown, a quarter right, and 19 % got a wrong framing flagged inferred (2 flagged known).
* what any byte means, checksums, which side is talking, and **what to reply**.

Even **known** is a statement about the signal, not about the sender: the latest frames all obeyed the rules of section 4a.
A protocol of somebody's own that obeys the same rules is, on the wire, the same thing.

## 4a. What "known" means, and what is proved about it

| Protocol | A good frame | Known after |
|----------|--------------|-------------|
| UART | every pulse a whole number of bits, a good stop bit, and the byte the receiver delivered is the byte on the wire; with parity, the right parity bit. Without parity a break is neither good nor bad | 15 in a row |
| SPI | a burst between two gaps is a whole number of 8 clocks, and the data moved only in the half of the clock the mode allows | 4 in a row |
| I2C | a burst is START, one or more groups of 9 clocks, STOP or repeated START, and data moved only while the clock was low | 4 in a row |
| CAN | the receiver found the CRC right | 4 in a row |

**Guarantee 1: `known` is never wrong in this sense, for any signal at all**, noise included (`formal/known`, by induction on
the RTL). Whenever `known` is set, that many frames have ended well since a rule was last broken (the first of them may be the
frame in which that happened).

**Guarantee 2: a clean UART signal is always recognised** (`formal/clean_uart`, by induction, for signals of any length and
any data). Clean means:

* 8 data bits, no parity, one stop bit; idle high; the second wire still;
* a sender's clock within **1.2 %** of 1200, 2400, 4800, 9600, 19200, 38400, 57600 or 115200 baud, and edges up to **0.4 %**
  of a bit early or late. At 230400 to 1M the proof covers only bit times of a whole number of 60 MHz clocks (257 to 264,
  130 to 132, 65, 60), since a rounding of one clock is already more than the 1/58 of a bit it allows. Real signals at those
  rates are tested, not proved;
* frames follow each other at once or after a pause: high for 12 bits or more, under 17 ms;
* among the first 12 pulses is a single bit, and among the measured ones a low level of 3 bits or more;
* the first pause comes early enough for 15 frames after it within the 255 edges measured (10 frames in are enough);
* the bytes do not also read as 15 good frames of a shorter length (one byte repeated without a pause can);
* a pause of 10 bits or more comes after the measurement, and the next frame does not begin within the two clocks in which the
  receiver is switched on.

Then the bit time is measured within 1/58, the frame length is 10, the signature is UART and no other, the receiver is loaded
with the timing of the exact rate within 650 clocks, starts in the next pause, and **from its 16th frame on the
protocol is known and stays known**. The proofs join through some arithmetic (which rate a bit time belongs to, when the
receiver samples), which `CleanUartTest` in `sw/tests/test_autodetect.py` checks for every bit time allowed.

There is no such proof for SPI, I2C, CAN, parity or the inferred protocols: those are tested (section 7a).

**Optional calibration byte.** If the user's sender can send `0x01` first, two compares and two flip-flops settle the bit
order: it arrives as is, or mirrored, or calibration failed (`calibrate()` in the model). Cheap enough to include. It
settles nothing about meaning or replies, and nothing depends on it.

## 5. Reporting, and bytes with no host

* `P4` high at reset starts detection. A host can also start it, or stay in charge as today.
* `P2` = transmit enable (section 6); `P3` = the next byte received is the calibration byte.
* `P6` = a program is loaded and running; `P7` = the protocol is known; `P8` = bytes were lost (sticky).
* Registers for a host, if there is one (`sw/host/protoemu.py` reads them):

  | Address | Access | Content |
  |---------|--------|---------|
  | `0x28` | RW | write bit 0: 1 start, 0 stop. Read: bit 0 on, 1 loaded, 2 known, 3 bytes lost, 4 transmit allowed, 5 matched, 6 the parity is odd, 7 a break was seen |
  | `0x29` | R | matched signature, counted from 0 in the order of the table in section 3 |
  | `0x2A`, `0x2B` | R | the features, low byte first |
  | `0x2C` to `0x2E` | R | the bit time in clocks, low byte first (20 bits) |
  | `0x2F` | R | frame length in bit times, 0 for none |

  **Confidence:** loaded and known = the frames obey the protocol; loaded and matched = named, not checked yet; loaded and
  neither = **inferred**; matched and not loaded = recognized but not receivable (it keeps listening). While the detector
  loads an engine, host reads return other
  registers, so read the report until two passes agree.
* **Received bytes go out on a UART, `P5`, 115200 8N1:** engine 1 is loaded with `uart_tx` and a byte mover pops engine
  0's RX FIFO into engine 1's TX FIFO. No host is involved. A source faster than 115200 overflows the queues (16 bytes, then 8) on
  anything long, which `P8` shows. A FIFO sends each byte as `uart_tx` does, so for a detected UART the mover should
  reverse the bits (`uart_rx` delivers them mirrored); this is wiring.
* For frames shorter than 8 data bits, the word is in the **low bits** and the bits above it are left over from the
  previous word. The mover should mask them.

## 6. Sending: off unless every safeguard holds

| # | Safeguard | How it is enforced |
|---|-----------|--------------------|
| 1 | A stored signature matched; never an inferred protocol | the gate takes the controller's `matched` flag and the signature |
| 2 | 31 good frames in a row (section 4a) | a 5-bit count; one bad frame clears it |
| 3 | The user set the transmit-enable pin | `P2` high, **and seen low since reset**, so a switch left on does nothing; low stops at once |
| 4 | Pull low only | in automatic mode the pad's output is tied 0 and its enable is ANDed with the gate |

Without all four, the chip is receive-only: the output enables are 0. The model is `TxGate`, `load_tx()` and `pad()`.

Only three signatures can ever send. **UART** (`uart_tx`), on the **second** pin: a UART sender drives its own wire both
ways, so pulling that wire would fight it. **I2C** (`i2c_master_arb`) and **CAN** (`can_frame_tx`), on the shared wires.
SPI is left out (the reply wire is not one of the two observed, and there is no matching role), and the protocols that are
only named have no program.

What this does **not** protect against:

* Open drain needs a pull-up, and only avoids fights on wires where nobody drives high. Safeguard 4 cannot see how the
  other side drives.
* Confirmed means that the frames obey the rules of section 4a, not that the sender expects an answer.
* The gate watches, it does not know **what** to send; the bytes still come from a host or another source.
* Nothing is judged while the chip itself is sending.
* `i2c_master_arb` starts as soon as it has a byte. The RTL should also wait for an idle bus before it lets a frame start.

## 7. Limits

* A stream with **no idle time at all** is identified but its bytes are not passed on: the receiver is enabled only after
  10 bit times of quiet, so that it starts on a word boundary.
* A tick can last a whole or a half number of clocks (7.5 at 1 Mbit/s). An inferred serial protocol is not loaded if 8 such
  ticks miss its bit time by over 3 %; a matched one always gets the timing of its exact rate.
* The generic clocked receiver needs a half period of 8 clocks or more (checked on the RTL up to 3.75 MHz).
* Frames of 11 units are received if the last data bit is a parity bit (8E1, 8O1). 9 data bits, and 12 units, are not.
* An I2C master that holds the clock low for more than four half periods between bytes splits its bursts, and stays "unknown"
  or matched. So does an SPI master that pauses inside a byte.
* NEC, 1-Wire, PS/2, WS2812, USB low-speed and Manchester are **only named**: the detector's ROM has no receiver for them, so
  no byte comes out, and they are never "known", since no frames are checked. Programs for most of them are in `programs/`, for a host to load.
* PS/2 needs about four bytes: after one to three the chip may guess SPI mode 2. Manchester of any kind gets the same name
  (also an unknown one), and only WS2812-like timing (800 kHz) is named, not the 400 kHz of older LEDs.
* DMX512 that never pauses for 10 bits is matched but its receiver does not start. LIN at a rate that is not in the UART table is inferred, without the hint.
* Nothing that uses more than two wires is recognized.
* **Spikes of 4 clocks or more** (67 ns) get through the filter, and about one such spike per 25 edges is enough for
  "unknown" on most traffic. A longer filter would cost the fastest signals.
* **Edge jitter** of 5 % of a bit is harmless; at 15 % nothing is identified.
* Short captures are mostly "unknown": a UART needs 12 good frames, and I2C a whole transaction after the first.

## 7a. How often it is right

`python sw/model/stress.py` makes 18,000 random cases (18 kinds of traffic, 10 conditions, 100 each; synthetic
waveforms) and scores each. **Right**: correct, with settings that would receive it. **Unknown**: nothing loaded, nothing
claimed. **Guess**: wrong, but flagged inferred or only matched. **Wrong-known**: called known at any moment, and wrong. Like the chip, a case keeps
making attempts, with the two filters in turn, for as long as its traffic lasts.

| Condition | right | unknown | guess | wrong-known |
|-----------|------:|--------:|------:|------------:|
| clean | 99.5 | 0.5 | 0.0 | 0 |
| jitter 5 % of a bit | 97.4 | 2.5 | 0.1 | 0 |
| jitter 15 % | 34.9 | 65.1 | 0.0 | 0 |
| listening starts mid-message | 96.7 | 3.2 | 0.2 | 0 |
| spikes of 1 to 3 clocks | 99.6 | 0.4 | 0.0 | 0 |
| spikes of 6 to 60 clocks | 76.5 | 21.0 | 2.5 | 0 |
| sender stops after about 24 edges | 23.9 | 70.4 | 5.6 | 0 |
| about 60 edges | 47.6 | 50.3 | 2.1 | 0 |
| about 150 edges | 93.4 | 6.4 | 0.2 | 0 |
| sender never pauses | 99.8 | 0.2 | 0.0 | 0 |
| **all** | **76.9** | **22.0** | **1.07** | **0** |

(Percent. Part of "right" is correctly saying nothing for noise.) Without heavy jitter, long spikes and short captures
(5 of the 10 conditions) 98.6 % are right.

**No answer was called known and wrong**, here or in the other sets (55,600 cases in all; [verification.md](verification.md),
section 4a). Before the frames were checked it was 1 in 1,000. A sender that never pauses is recognised, but stays "matched": its
receiver cannot start, so there are no frames to check.

Seven of the 18 kinds are the protocols added last. They are harder in short captures (WS2812 takes 20 cells, USB 24 changes, PS/2
a few bytes), which is why these numbers are lower than an earlier version of this table. **The older kinds lost nothing that matters:** on
the same 11 kinds the detector was right in 79.8 % before and 79.8 % now, with 0.40 % wrong guesses instead of 0.35 %, nearly all under
long spikes.

**On the Verilog.** `python sw/model/stress_rtl.py` lets `src/` decide the same cases in Icarus and compares each decision with
the model's, field by field. It takes seconds a case, so only a sample is run. The checks after the decision are compared
by the random whole-chip test. A second, nastier set and what it found: [verification.md](verification.md), section 4a.

## 8. Cost

The detector's size has not been measured by itself in the hardened design. The whole chip, detector included, used 66 % of
the 8x4 core. It was 65 % before the checks of section 4a, the chip select and the ticks of half a clock were added.
Recognising seven more protocols, and shorter slow paths, add 10 % to the cells of the chip before layout (26,891 generic cells
against 24,356); not laid out yet.

## 9. What is proved

| Property | Where |
|----------|-------|
| Listen only: no pad of the observed bus is driven unless every safeguard of section 6 holds, and never high | `formal/tx_gate` |
| The controller: off unless asked, a host stop holds, it writes only what it needs and only to a stopped engine, `known` only for a loaded receiver whose signature matched | `formal/autodetect` |
| Counters do not wrap, a frame length needs 12 good frames, confirmation 31, results hold still after listening | `formal/detect_measure` |
| `known` only while the frames obey the rules, for any signal | `formal/known` |
| A clean UART signal is recognised and becomes known | `formal/clean_uart` |

Each folder also has broken copies of the design that must fail. Details: [verification.md](verification.md).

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
| `P6`, `P7`, `P8` | `uo[3]` to `uo[5]` | loaded, known (section 4a), bytes lost | **yes, without the enable pin** |

**Do not wire `P5` to `P8` to the unknown device.** The safety rule covers driving the observed bus (`P11`, `P12`) only.
The chip's own report pins always drive.

Registers: section 5. The host's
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

For a clocked bus the receiver is enabled once the clock has rested, and the data line has held still, for 4 half
periods.

**Formal.** A proof of `tx_gate.v` for any inputs (`formal/tx_gate`): the pads never drive high; they pull only on the matched protocol's
pads, only when an engine asks, only while the frames are confirmed and `P2` is high, only if `P2` has been low since
reset and the bus has been quiet; with the detector off the block is transparent. The controller and the measurement
have their own proofs ([verification.md](verification.md)).

**Cost (Yosys 0.72 `synth`, generic cells).** The whole chip was 21,126 cells, against 14,353 without the detector.
