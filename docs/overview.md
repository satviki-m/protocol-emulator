# Overview for judges

**A chip that is told its protocol after it is made.** A protocol is not fixed in hardware: it is a table of up to 32
states that a host writes over SPI. Two identical engines run such tables. The same silicon sends UART, drives WS2812
LEDs, arbitrates on a CAN wire or clocks JTAG, and a protocol nobody planned for is a new table, not new Verilog.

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
```

A state of the table says: how long to stay, what to do to the pins, what to do with the data (shift, sample, send or
receive a bit through the stream blocks), and which state comes next on which condition.

## What is in it

| | |
|---|---|
| Engines | 2, each with 3 outputs and 2 inputs on any pins |
| Helpers in hardware | bit stuffing, NRZI, CRC of 1 to 16 bits, receive resynchronisation, arbitration and open drain |
| Programs | 35 in `programs/`, many covering only part of their protocol ([README](../README.md)) |
| Host software | compiler, upload image builder, MicroPython library, a local web page |

## Why believe it works

* **For any table**, including ones not written yet, the engine is proved equal to a second description of it
  (k-induction).
* **17 of the 35 programs** have proofs about their wire behaviour, two of them because their tables are identical to the
  UART ones; one more has a bounded check. CI does not yet run the jobs for six of the 17.
* The rest, the host interface, FIFOs and pins are **tested in simulation only**.
* The gaps, including a known defect and two proofs that would also pass for a silent program, are listed in
  [verification.md](verification.md).

## What is not done

* The last finished layout run passed DRC, LVS and antenna checks at about 39 % of the area, but **missed 60 MHz** at the
  slow corner (-2.6 ns). Precheck and gate-level simulation have not run.
* The byte FIFO defect is fixed on a branch that is not merged here.
* **Protocol auto-detection** (listen to an unknown signal, set an engine up to receive it) is a design and a Python model
  ([autodetect.md](autodetect.md)). It is not in this chip.
* Nothing has run on an FPGA, a board or silicon, or against a real device.

## Where to look

| To see | Open |
|--------|------|
| the design and its reasons | [README](../README.md) |
| what is proved, bounded, tested or unchecked | [verification.md](verification.md) |
| demos on the board, and safe wiring | [bringup.md](bringup.md) |
| the datasheet page | [info.md](info.md) |
| how AI was used | [ai-usage.md](ai-usage.md) |
