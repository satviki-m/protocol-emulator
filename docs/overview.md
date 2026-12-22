# Overview for judges

**A chip that is told its protocol after it is made.** A protocol is not fixed in hardware: it is a table of up to 32
states that a host writes over SPI. Two identical engines run such tables. The same silicon sends UART, drives WS2812
LEDs, arbitrates on a CAN wire or clocks JTAG, and a protocol nobody planned for is a new table, not new Verilog. A second
block, the **protocol detector**, can listen to a signal with no host, work out what it is and set an engine up to receive it.

Target: Tiny Tapeout, IHP 130 nm CMOS5L, 8x4 tiles. **Not yet manufactured.**

## Block diagram

```mermaid
flowchart LR
    host([Host<br/>SPI]) --> spi[SPI slave] --> regs[Registers]

    subgraph engine["Engine (two of these)"]
        direction TB
        table[State table<br/>32 words] --> sm[State machine<br/>timers, counters,<br/>shift registers]
        tick[Tick generator] --> sm
        txf[Send FIFO<br/>8 bytes] --> sm
        sm --> rxf[Receive FIFO<br/>8 bytes]
        sm <--> blocks[Stream blocks<br/>bit stuffing, NRZI, CRC]
    end

    regs -- table, settings --> engine
    regs <-- bytes --> engine
    engine --> matrix[Pin matrix]
    matrix -- inputs, through synchronizers --> engine
    matrix <--> pins([19 protocol pins<br/>5 in, 6 out, 8 both])
    engine --> irq([Interrupt pin])
    pins -- "P11, P12" --> det[Protocol detector<br/>measure, match,<br/>load from ROM]
    det -- "loads tables, moves bytes" --> regs
    det --> gate[Transmit gate] --> pins
```

A state of the table says: how long to stay, what to do to the pins, what to do with the data (shift, sample, send or
receive a bit through the stream blocks), and which state comes next on which condition.

## What is in it

| | |
|---|---|
| Engines | 2, each with 3 outputs and 2 inputs on any pins |
| Helpers in hardware | bit stuffing, NRZI, CRC of 1 to 16 bits, receive resynchronisation, arbitration and open drain |
| Programs | 38 in `programs/`, many covering only part of their protocol ([programs.md](programs.md)) |
| Detector | recognizes UART, SPI, I2C and CAN timing, or infers a simple receiver; only listens unless four safeguards hold |
| Host software | compiler, upload image builder, MicroPython library, a local web page |

## Why believe it works

* **For any table**, including ones not written yet, the engine is proved equal to a second description of it
  (k-induction).
* **24 of the 38 programs** have proofs about their wire behaviour, two of them because their tables are identical to the
  UART ones; one more has a bounded check.
* The host side (SPI slave, registers, byte FIFOs, pin matrix) is proved.
* The detector's **transmit gate is proved**: the chip cannot drive the observed bus without every safeguard. The rest of
  the detector has two chip-level tests and a random comparison with a
  Python copy of it, no proof.
* The gaps are listed in [verification.md](verification.md), with the detector's accuracy and false-confidence numbers.

## What is not done

* **The present design has not been hardened.** A later run on an older commit (`b4e4820`) built and passed precheck and
  the gate-level test; its 60 MHz timing has not been read, and the run before missed it by 2.6 ns. Since then the pulse
  timer and the detector were added: estimated 57 % of the area against a target of 60 %.
* Nothing has run on an FPGA, a board or silicon, or against a real device.

## Where to look

| To see | Open |
|--------|------|
| the project and how to try it | [README](../README.md) |
| how a protocol is written | [isa.md](isa.md) |
| the design and its reasons, as first planned | [history.md](history.md) |
| what is proved, bounded, tested or unchecked | [verification.md](verification.md) |
| demos on the board, and safe wiring | [bringup.md](bringup.md) |
| the datasheet page | [info.md](info.md) |
| how AI was used | [ai-usage.md](ai-usage.md) |
