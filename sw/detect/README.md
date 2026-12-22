# Protocol auto-detection

`detect.py` looks at the times at which signals change and says which known protocol it is, with its settings, and which
shipped program goes with it. It runs on a PC and uses only the Python library.

```
python sw/detect/detect.py capture.csv
```

The CSV is what most logic analyzers export: a header `time,<name>,...`, then the time in seconds and each level (0/1).

| Recognized | Signals | Needs | Reports | Program suggested |
|------------|---------|-------|---------|-------------------|
| UART, idle high | 1 | 3 bytes or more, some single-bit pulses | baud, framing, bytes | `uart_rx` (8N only) |
| CAN | 1 | one whole frame whose CRC is right; a standard bit rate | bit rate, identifiers, data | `can_frame_rx_var` |
| I2C | 2 (which is SCL is found) | a START to STOP | clock rate, addresses, data, ACK | `i2c_master_write1` |
| SPI | clock and data, chip select optional | whole bytes | mode, clock rate | `spi_master_mode0` (mode 0 only) |
| 1-Wire, standard speed | 1 | reset, presence, 8 slots | first byte | none |
| NEC infrared (demodulated) | 1 | one whole message | address, command, repeats | none |

Anything else is **unknown**, with the commonest pulse widths. No state table is ever made up.

Limits worth knowing:

* **A short UART capture can be ambiguous.** Seven data bits with parity and eight without are the same waveform when
  there are few bytes. The result then lists what else fits (`also_fits`): capture more, varied bytes.
* "Program suggested" is not always a listener. The chip cannot listen to I2C, and its SPI programs are a controller or
  a device, not a sniffer.
* USB, WS2812 and everything else not in the table come out as unknown.
* Tested on synthesized waveforms only, with up to 2 % sender clock error and a little edge jitter. **No real capture has
  been tried**: no ringing, slow edges or glitches.

## Getting the edges

Nothing here captures yet. The options, with today's hardware:

### The demo board's microcontroller (the way to do it)

The microcontroller is wired to the chip's pins, so a signal on `P0`..`P4` or `P11`..`P18` can be read by it directly,
without the chip. `board.connect()` leaves those pins as inputs; stop any engine that drives the pin first.

* **PIO sampling into RAM with DMA** can take samples at a fixed rate of 10 MHz or more, which is at least 10 samples
  per bit for every protocol above. Convert the samples to edges afterwards. The limit is RAM: at one byte per sample,
  200 KB holds 20 ms at 10 MHz or 200 ms at 1 MHz, so pick the rate to suit the signal (NEC needs about 70 ms, and 1 MHz
  is plenty for it).
* A MicroPython `Pin.irq` handler is far simpler but its latency is in the tens of microseconds (an estimate): usable for
  NEC, not for UART at 115200 or faster.

To check before writing it: which RP2040 or RP2350 board you have (the current SDK puts `uio` on GPIO 25..32, which on
an RP2350 needs the PIO's GPIO window moved), and that your MicroPython has `rp2.DMA`.

### The chip, today

Not practical. It has no timer that stamps edges. A state table could count ticks in its 4-bit counter and push the count
at each edge, but the count wraps at 16, edges are missed while it pushes, and the receive FIFO holds **8 bytes**. The
host needs a status read and a data read per byte, 32 SPI clocks, so 32 us at a 1 MHz SPI clock before any MicroPython
overhead. Eight edges of burst is less than one UART byte can have.

### What a pulse-width timer block would need

* One free-running counter for all watched inputs, so that SPI and I2C keep the order of their edges. Four inputs cover
  SPI with chip select.
* An entry per edge: the levels of the watched inputs and the time since the previous entry.
* Range and resolution: from under 0.1 us (a 1 MHz CAN bit should be measured to a few percent) to 9 ms (the NEC
  leader). A 16-bit count with a selectable prescaler does it; without a prescaler 9 ms at 60 MHz needs 20 bits.
* An entry, or a flag, for a count that overflowed, and a sticky flag for entries lost.
* A much deeper buffer than 8 bytes, or a faster way out. One NEC message has 68 edges and a full CAN frame about as many
  or more; at three bytes per entry, 128 entries are 384 bytes. Without that, the host must keep up with the edge rate,
  and today's SPI link (one register per chip select) cannot do that for UART at 115200.
* Arm and trigger: start at the first edge, stop on a full buffer or after a quiet time.
* Nice to have: a filter that drops pulses shorter than a few clocks.
