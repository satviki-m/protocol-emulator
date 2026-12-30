# Using the chip from a host

You need Python 3 and a copy of this repository; nothing to install to make the files. To *run* them you also need a
Tiny Tapeout demo board with MicroPython and this design on its chip, which does not exist until the chip is made.

```
git clone <this repository's URL>
cd <the folder it made>
python sw/ui/app.py
```

(On macOS and Linux, type `python3` where this page says `python`.) The last command opens a page on your own computer;
stop it with Ctrl+C.

1. **Choose what the chip should do**, from the list below or with your own `.sm` program.
2. **Choose pins and a speed.** Everything else each shipped program needs is already set.
3. **Make the files.** The page writes `sw/ui/out/<program>/` and shows the wiring. With a board plugged in by USB and
   `python -m pip install mpremote` done once, **Run on the board** copies the folder to the board and runs its
   `main.py`. Edit `main.py` to change what is sent; making the files again overwrites it.

| Program | What it does |
|---------|--------------|
| `uart_tx`, `uart_rx` | Send, or receive, serial data (8N1) |
| `uart_tx_parity`, `uart_rx_parity` | The same with an even or odd parity bit |
| `uart_tx_2stop` | Send serial data with two stop bits |
| `spi_master_mode0` to `spi_master_mode3` | SPI master: send a byte and read the answer |
| `spi_master_long_mode0` to `spi_master_long_mode3` | SPI master: messages of any length, chip select low throughout |
| `spi_peripheral_mode0` to `spi_peripheral_mode3` | SPI peripheral; `pin_select` takes the master's chip select |
| `i2c_master_write1`, `i2c_master_arb` | I2C master writing one byte; `_arb` backs off if another master wins |
| `i2c_target` | I2C target (slave): receives the bytes a master writes to its address |
| `can_frame_tx` | Send CAN frames: waits for a quiet bus, and on engine 0 sends again after losing it |
| `can_frame_rx`, `can_frame_rx_var` | Receive CAN frames with one data byte, or with 0 to 8 |
| `can_frame_rx_ack` | Receive CAN frames with 0 to 8 data bytes and acknowledge the good ones |
| `can_error_frame` | Watch for CAN error frames, or send one |
| `usb_ls_token_tx`, `usb_ls_token_tx_eop` | Send a USB low-speed token; `_eop` adds the end of packet |
| `usb_ls_host` | USB low-speed host: whole transactions (engine 0) |
| `eth_10base_t_tx` | 10BASE-T Ethernet: link pulses, and whole frames on engine 0 (`sw/host/ethernet.py` makes the bytes) |
| `usb_ls_packet_tx` | Send a USB low-speed handshake or data packet |
| `usb_ls_token_rx`, `usb_ls_token_rx_eop` | Receive USB low-speed tokens; `_eop` waits for the end of packet |
| `ws2812_tx` | Drive WS2812 (NeoPixel) LEDs |
| `flag_watch` | Report every time a signal falls |
| `i2c_master` | I2C master with reads, repeated START and clock stretching |
| `onewire_master` | 1-Wire master |
| `ps2_rx`, `ps2_tx` | Receive from a PS/2 keyboard or mouse; send it a command |
| `midi_tx`, `midi_rx` | MIDI out and in |
| `dmx_tx` | Send DMX512 |
| `dali_tx` | Send DALI |
| `nec_tx` | Send NEC infrared remote-control codes |
| `jtag_master` | JTAG controller |
| the rest of `programs/` | Servo out and in, shift registers, SK6812, LIN, Manchester receive, SWD, I2S, NEC receive, DHT sensors: [programs.md](programs.md) |

CAN and USB need a transceiver or other outside circuit, and each program has limits: read the comment at the top of
`programs/<name>.sm`.

> Tested on a PC against a fake register map (`python -m unittest discover -s sw/tests`), and examples in simulation.
> **Not tried on a board or under MicroPython.** The board setup (`sw/host/board.py`) is written from the source of Tiny
> Tapeout's SDK and assumes the design is on the board's chip as `tt_um_protocol_emulator`.

### Without the page

Make an image on the computer, then upload it from your own code on the board:

```
python sw/compiler/smimage.py programs/uart_tx.sm uart_tx.json pin_line=P11 bit_rate=115200
```

(The tick period may end in .5: at 1 Mbit/s with 8 ticks a bit it is 7.5 clocks.)

Save this as `main.py` in the same folder:

```python
import board, protoemu

chip = board.connect()          # selects the design, starts a 60 MHz clock, resets, checks the chip answers
engine = chip.engine(0)         # the chip has engines 0 and 1
engine.load(protoemu.load_image("uart_tx.json"))     # stops the engine, uploads, empties the FIFOs
engine.start()
engine.send(b"hello\r\n")       # waits while the send queue is full
print(engine.status())          # enabled, busy, FIFO flags, rx_overflow
engine.stop()
```

Then copy the library, the board setup and the image to the board, and run it:

```
python -m mpremote cp sw/host/protoemu.py sw/host/board.py uart_tx.json : + run main.py
```

On another board, make the transport yourself: `protoemu.Chip(protoemu.SPITransport(spi, cs_pin))`. The host SPI is
`ui_in[0]` = SCK, `ui_in[1]` = CS_N, `ui_in[2]` = MOSI, `uo_out[0]` = MISO, mode 0, at most a sixth of the chip clock.

Things to know:

* **Queues:** engine 0 holds 2048 bytes to send, engine 1 only 8.
* **USB, Ethernet and WS2812 transmit:** `send()` the whole frame *before* `start()`, or the engine can run out of bytes
  mid-frame. For the next frame, `stop()`, `send()`, `start()`. **CAN** frames can be queued on engine 0 at any time; on
  engine 1 do as for USB.
* **Receiving:** `engine.read(n, timeout_ms=1000)` returns up to `n` bytes, `engine.read_available()` what is waiting
  now. The receive queue holds 16 bytes and drops the rest: check `status()["rx_overflow"]`.
* **Pins:** `P0`..`P4` are `ui_in[3..7]` (inputs), `P5`..`P10` are `uo_out[2..7]` (outputs), `P11`..`P18` are
  `uio[0..7]` (both). Open drain only works on `uio`.
* What a program expects from the host (byte order, result bytes) is in the comment at the top of the program.
  Settings are listed at the top of [`sw/compiler/smimage.py`](../sw/compiler/smimage.py), the shipped programs' presets in
  [`sw/compiler/presets.py`](../sw/compiler/presets.py).
