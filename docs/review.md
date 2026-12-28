# Adversarial review of `src/`

Scope: every file in `src/`, read for bugs in the detector, the transmit gate, the pulse timer, the FIFOs, the host SPI
clock-domain crossing, reset and pin safety, and for long logic paths. Items 1 to 3 and 12 are fixed. The rest are open: each
is either by design, or a change of behaviour that needs a decision.

No place-and-route timing was available. Path depths are gate levels from Yosys `ltp` on a flattened generic netlist:
they rank paths, they are not delays.

## Fixed

### 1. A host read of an empty receive FIFO could lose a byte

The SPI slave takes the register value one clock before it raises `rd_pulse`, and `rd_pulse` popped the FIFO. A byte
pushed by the engine between the two was popped although the host had been given 0.

* **Failing case:** `SEL=0`, read `RX_DATA` on an empty FIFO, push `0xC7` in the load clock. The read returns `00`, the
  next read also returns `00`.
* **Fix (`project.v`):** pop for the host only if the FIFO had a byte in the clock the value was taken. The same case
  now returns `00`, then `c7`.

### 2. Pads were undefined until the first clock edge

Reset is synchronous, so while `rst_n` is low and no clock has arrived, `uio_oe` came from registers holding anything:
a pad, the observed bus included, could be driven. Simulation does not show it (an unknown enable reads as "off").

* **Fix (`project.v`):** `uio_oe` is forced to 0 while `rst_n` is low. The observed pins still go through `tx_gate.v`.

### 3. The longest logic path of the chip ran through the detector

Measuring a pulse (subtract, round, compare), refining the bit time (23-bit add), then the mid-bit strobe and the six
frame trials, all in one clock: **90 gate levels**.

* **Why it can be cut:** the strobe and the end of a unit can only fire in a clock without an edge, because a unit is at
  least 4 clocks (the glitch filter). Without an edge the bit time is the registered one.
* **Fix (`detect_measure.v`):** compare against the registered bit time. The longest path is now 57 levels, and the chip
  is about 230 cells smaller.

## Since fixed

| # | Finding | Fix |
|---|---|---|
| 4 | Reset release was not synchronised. | `project.v`: two flip-flops; the chip takes and leaves reset on a clock edge. |
| 5 | The open gate did not notice that the sender had gone. | 17 ms of silence clears the count of good frames. |
| 6 | Host reads while the detector loaded an engine returned another register. | `host_regs` has its own read address. Writes are still dropped, and the loader leaves `SEL` at 0. |
| 10 | One busy wire never reached the decision. | Decide at 255 edges on either input. |
| 11 | A host read popped at the address byte, so an aborted read lost a byte. | Pop after the data byte. |
| 13 | A read latched while the detector had the bus could pop a byte the host never got. | Pop only if the value was a FIFO byte when taken. |
| 14 | The loader overwrote engine 1's stuffing and CRC reset values. | It writes them for engine 0 only. |

## Open, by design or left

| # | Finding | Why it is left |
|---|---|---|
| 7 | Stopping the detector hands the pads to the engines at once. | "Transparent when off". Disable the engines first. |
| 8 | The host and the detector share FIFOs. | Documented in [autodetect.md](autodetect.md). |
| 9 | A stream with no idle time is identified but not passed on. | Enabling mid-frame would pass wrong bytes. |
| 11 | `SCK` has no glitch filter. | A filter adds a clock of delay and would lower the highest SCK rate. |

## Looked at, nothing found

FIFO pointers, full and empty (and their proof); the host SPI synchronisers and their sampling; two flip-flops on every
engine input; the gate's safeguards, whose proof covers any inputs (the enable pin reaching the gate unsynchronised can
only close it); the engine's saved table word; pulse timer saturation and its reset; open drain and pin priority in the
pin matrix; table writes refused while an engine runs.
