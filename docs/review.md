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

**Not committed yet:** waiting for a side-by-side comparison with the previous detector.

Measuring a pulse (subtract, round, compare), refining the bit time (23-bit add), then the mid-bit strobe and the six
frame trials, all in one clock: **90 gate levels**.

* **Why it can be cut:** the strobe and the end of a unit can only fire in a clock without an edge, because a unit is at
  least 4 clocks (the glitch filter). Without an edge the bit time is the registered one.
* **Fix (`detect_measure.v`):** compare against the registered bit time. The longest path is now 57 levels, and the chip
  is about 230 cells smaller.

## Open

| # | Finding | Evidence and failing case | Proposed fix |
|---|---|---|---|
| 4 | **Reset release is not synchronised.** `rst_n` comes from the board and is used directly by every flip-flop. | Released close to a clock edge, some flip-flops leave reset one clock before others. | Two flip-flops in `project.v`: assert at once, release on the clock. |
| 5 | **The open gate does not notice that the sender has gone.** The count of good frames stays at 31 through any silence. | Confirm a UART, unplug it, connect something else that is quiet: with `P2` high the chip may still pull `P12`. Bad frames from the new device close the gate, silence does not. | Clear the count when both inputs have been quiet for the 17 ms that already saturate the width counters. Changes the model too. |
| 6 | **Host accesses while the detector loads an engine** (about 620 clocks) go wrong. | The detector owns the register bus, address included: any read, `AUTO` too, returns another register; writes other than `AUTO` are dropped; `SEL` is left changed. | Give `host_regs` a separate read address for the host. Until then: document that the host re-reads until stable and sets `SEL` afterwards. |
| 7 | **Stopping the detector hands the pads to the engines at once**, without safeguards. | An engine set up to reply on `P12` with a byte queued: write `AUTO=0` and it is sent. By design ("transparent when off"). | Say so in the docs: disable the engines before stopping the detector. |
| 8 | **The host and the detector share FIFOs.** | While bytes are passed to `P5`, a host read of engine 0's `RX_DATA` takes some of them; a host write to engine 1 in the clock of a move is lost. | Document. Writing an engine's `CTRL` already stops the passing. |
| 9 | **A stream with no pause is never received.** | The receiver is enabled only after 11 bit times of quiet, so back-to-back traffic waits in that state for ever. As in the model. | Time out and enable on the next idle-level edge, or document. |
| 10 | **One busy wire never reaches the 500-edge decision.** | Each pin's count stops at 255; the decision waits for 17 ms of silence. As in the model. | Count to 511, in model and RTL together, or keep the documented behaviour. |
| 11 | **Host SPI:** a read pops at the address byte, and `SCK` has no glitch filter. | A read aborted after the address byte loses that byte. A ringing `SCK` edge shifts the frame until `CS_N` rises. | Document. |
| 12 | **Fixed. The detector's measurements had no reset.** | Registers `0x2C` to `0x2E` (bit time) read anything until a detection had started, and unknown in gate-level simulation. | Done: reset clears them; the bit time reads all ones, "none yet". Engine tables still have no reset. |

## Looked at, nothing found

FIFO pointers, full and empty (and their proof); the host SPI synchronisers and their sampling; two flip-flops on every
engine input; the gate's safeguards, whose proof covers any inputs (the enable pin reaching the gate unsynchronised can
only close it); the engine's saved table word; pulse timer saturation and its reset; open drain and pin priority in the
pin matrix; table writes refused while an engine runs.
