# Programming model (ISA)

A program is a state table for one engine. This page describes what the table can say; the compiler is
[`sw/compiler/smc.py`](../sw/compiler/smc.py) and the hardware [`src/engine_slice.v`](../src/engine_slice.v). Where they
and this page differ, they are right.

## An engine

| Part | Size |
|------|------|
| state table | 32 words of 51 bits |
| counters `c0`, `c1` | 4 bits each |
| transmit and receive shift registers | 8 bits each, with an 8-byte FIFO to and from the host |
| outputs `line`, `sck`, `cs` | each on a pin of its own choice |
| inputs | two, each on a pin of its own choice |
| tick | one every `period` chip clocks (0 or 1: every clock) |

## Source form

```
state NAME { dwell N; ACTIONS; on CONDITION -> A; on CONDITION -> B; else -> C }
```

`#` starts a comment. The first state is state 0, where the engine begins. Text outside `state` blocks is ignored, except
`config key=value` lines read by the image builder. A state has at most two `on` arcs and must have an `else`. The
compiler rejects a missing target or an unreachable state.

## Timing rules

1. A state lasts `dwell + 1` ticks (`dwell` 0 to 31).
2. A state's **actions happen on entering it**, all on the same clock.
3. Its **conditions are tested on leaving it**, on the last of those ticks. The first true `on` arc wins, else `else`.
4. `send_raw` and `send_data` do not wait for a byte: with the FIFO empty they send what the send register last saw.
   Test `tx_nonempty` first. With resynchronisation on, edges that keep coming faster than half a `dwell` hold a `recv_*`
   state for as long as they last.
5. At reset the engine is in state 0 and applies only its pin actions and dwell. State 0's counter and data actions run
   only when it is entered again. Pins with no action start as `line`=1, `sck`=0, `cs`=1.
5. Inputs pass two flip-flops before the engine sees them.

## Actions

| Action | Effect |
|--------|--------|
| `pins line=0 sck=1 cs=1` | set any of the outputs; the others hold |
| `pins line=z` (or `sck=z`, `cs=z`) | release the output: the engine stops driving it and keeps its value; `0` or `1` drives it again. Ops that change `line` (`shift_out`, `send_*`) change only its value |
| `c0 = N`, `c1 = N` | load 0 to 15 (both in one state only with the same value) |
| `c0--`, `c0++`, `c1--`, `c1++` | count |
| `c1 = rx`, `c1 = sh` | load the low 4 bits of the received byte, or of the byte to send: variable lengths |

and at most **one** data action per state:

| Data action | Effect |
|-------------|--------|
| `pull` | take the next byte from the host into the send register (wait for `tx_nonempty` first) |
| `shift_out`, `shift_out_msb` | put the next bit of it on `line`, least or most significant first |
| `sample` | shift the input into the receive register, first bit ending on top |
| `push` | give the received byte to the host |
| `push_c0`, `push_time` | give the host the counter as a result code, or the last pulse width in ticks |
| `send_data`, `send_raw` | put the next bit on `line` through CRC, stuffing and NRZI (`data` counts in the CRC); takes new bytes from the host by itself, most significant bit first |
| `send_crc`, `send_stuff` | send the next CRC bit, or the stuff bit that is due |
| `rx_start` | start a received frame: clear CRC, stuffing and error state |
| `recv_data`, `recv_raw` | receive a bit through NRZI, stuff-bit removal and (`data`) the CRC check. Stuff bits are dropped and `c0--` does not count them |
| `push_status` | give the host: bit 0 CRC good, bit 1 a stuffing error was seen |

## Conditions

| Condition | True when |
|-----------|-----------|
| `always`, `never` | |
| `c0_zero`, `c1_zero` | the counter is 0 |
| `tx_nonempty` | the host has a byte waiting |
| `in_low`, `in_high` | the first input |
| `in2_low`, `in2_high` | the second input |
| `se0` | both inputs low |
| `rx_lsb` | the last bit sampled was 1 |
| `arb_lost` | the last bit sampled differs from `line`: another driver won the bus |
| `stuff_due` | the next bit to send must be a stuff bit |
| `edge` | the first input has changed since this state was entered |
| `long_pulse` | the last pulse on the first input lasted at least `PULSE_LONG` ticks |
| `timeout` | no edge on it for `PULSE_TIMEOUT` ticks |
| `crc_ok` | the receive CRC equals the residue: what `push_status` gives as bit 0 |
| `stuff_error` | a stuffing error was seen since the last `rx_start`: `push_status` bit 1 |
| `rx_match` | the received byte equals MATCH in the bits set in MASK: `((rx ^ MATCH) & MASK) == 0` |

A write to `PULSE_LONG` or `PULSE_TIMEOUT` reaches `long_pulse` and `timeout` one clock later: the engine compares one
clock early and keeps the result in a flip-flop, which takes the comparison out of the path that picks the next state.

Conditions are 5-bit codes. Codes 0 to 15 are the ones above, in the order `always`, `c0_zero`, `tx_nonempty`, `never`,
`rx_lsb`, `arb_lost`, `stuff_due`, `in_low`, `in_high`, `c1_zero`, `se0`, `in2_low`, `in2_high`, `edge`, `long_pulse`,
`timeout`; 16 is `crc_ok`, 17 `stuff_error` and 18 `rx_match`. A code with no condition is never true. An unused `on` arc is compiled as `always` to the `else` target.

## Settings outside the table

Set per engine by the host: tick period; bit stuffing (run length, ones only or either value), NRZI, CRC width,
polynomial, start value, residue and inversion; open drain; receive resynchronisation (an input edge during a `recv_*`
state moves the next sample to mid-bit); pulse thresholds, and a mode in which `sample` and `recv_*` take "was the last
pulse long?" instead of the input level; MATCH (0x25) and MASK (0x26) for `rx_match`, an address match without
spending states on it. At reset MATCH is 0x00 and MASK 0xFF, so `rx_match` holds when the received byte is 0x00. The
host may change them while the engine runs. An I2C target with 7-bit address A uses MATCH = A << 1, MASK = 0xFE (the
R/W bit is not compared).

## Pins

| Number | Chip pins | Direction |
|--------|-----------|-----------|
| `P0` to `P4` | `ui_in[3..7]` | input |
| `P5` to `P10` | `uo_out[2..7]` | output; an input may also read it, which links the two engines (it reads 0 while no signal drives it) |
| `P11` to `P18` | `uio[0..7]` | both; open drain works here |

31 means not connected (an unconnected input reads 1). If two signals choose one pin, engine 0 wins, then `line`, `sck`,
`cs`.

A released output (`pins line=z`) keeps its pin. On `P11` to `P18` the pin's output is turned off, so a pull-up or
another device sets the level. `P5` to `P10` cannot be turned off: there the pin keeps the last value driven (**pending
the owner's confirmation**). The image tool and the host library refuse to put a signal that the program releases on
`P5` to `P10`.

## Word layout

Least significant bit first:

| Bits | Field |
|------|-------|
| 0 to 8, 9 to 17 | the two `on` arcs: low 4 bits of the condition (high) and next state (5 bits, low) |
| 18 to 22 | the `else` arc's next state |
| 23, 24 | bit 4 of the first and of the second `on` arc's condition (conditions are 5 bits: codes 0 to 31) |
| 25, 26 | unused (0) |
| 27 to 28 | `c0`: none, load, count down, count up |
| 29 to 34 | `line`, `sck`, `cs`, 2 bits each: hold, low, high, release |
| 35 to 38 | data action |
| 39 to 43 | dwell |
| 44 to 47 | value to load |
| 48 to 50 | `c1`: none, load, down, up, `rx`, `sh` |

## Loading

The host writes each word through 7 staging registers while the engine is disabled, sets the settings and enables it.
The register map is at the top of [`src/host_regs.v`](../src/host_regs.v); [using.md](using.md) shows the library that
does this. Keep the SPI clock at a sixth of the chip clock or slower.
