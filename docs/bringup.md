# Bring-up and demos on the Tiny Tapeout board

**The chip has not been manufactured, and nothing on this page has ever run on a board or under MicroPython.** The board
setup (`sw/host/board.py`) is written from the source of Tiny Tapeout's SDK. What has been run is each demo's program and
Python against the repository's cycle-accurate chip model, with the wiring described here
(`sw/tests/test_bringup.py`, run by hand with `BRINGUP=1`; it takes minutes); the ones that need a real device were run with nothing attached. Section 6 lists the rest.

## 1. Before you connect anything

* **3.3 V only.** Put a level shifter on any 5 V signal (PS/2, many LED strips and UART adapters).
* **Join the grounds** of the board and whatever you wire to it.
* **`uo` pins (`P5` to `P10`) are always driven**, low when no engine uses them. Never wire one to something that drives.
  `ui` pins (`P0` to `P4`) are inputs. `uio` pins (`P11` to `P18`) are released until an enabled engine uses them.
* **Inputs you drive must not be driven by the board too.** If your board has switches on the `ui` inputs, leave them off.
* **CAN, USB, RS-485 (DMX), DALI, MIDI, LIN and infrared** need their transceiver or driver circuit for a real device.
* Keep the host's SPI clock at a sixth of the chip clock or slower (`board.py` uses 1 MHz).
* A chip built before commit `ddfa74f` can overwrite bytes in its FIFOs after 16 of them, with no warning.

| Protocol pin | Chip pin | Direction |
|--------------|----------|-----------|
| `P0` to `P4` | `ui[3]` to `ui[7]` | input |
| `P5` to `P10` | `uo[2]` to `uo[7]` | output |
| `P11` to `P18` | `uio[0]` to `uio[7]` | both; open drain works here only |

The board's microcontroller uses `ui[0..2]` and `uo[0]` to talk to the chip over SPI.

### The protocol detector

It is in the current RTL (`docs/autodetect.md`, section 11), but that has not been hardened. The repository checks it with
a proof of the transmit gate, two chip-level tests (`test/test_detect.py`) and the random chip test.

* **Do not wire `P5` to `P8` to the unknown device.** While the detector is on, the chip drives them.
* The unknown signal goes to `P11` (`uio[0]`) and, if it has a second wire, `P12` (`uio[1]`). Nothing else.
* Keep `P2` (`ui[5]`) **low**: high permits sending. Keep it low for a first look at any bus.
* `P4` (`ui[7]`) high as reset ends starts detection without a host. `board.connect()` holds it low during reset.
* Never on a bus that controls something that can hurt: a car's CAN bus, mains equipment, motors.
* The answer is marked **known**, **matched** or a **guess**. A guess can be wrong. Known means that the latest frames all
  obeyed the rules of that protocol, not that the sender is what you think it is.

## 2. Set up

On the computer, with Python 3, from the repository's root:

```sh
python -m pip install mpremote
python -m mpremote cp sw/host/protoemu.py sw/host/board.py :
```

**Step 0, does the chip answer?** Plug the board in by USB.

```sh
python -m mpremote exec "import board; board.connect(); print('chip answers')"
```

An error naming the design means the board's chip does not contain it; an ID error means SPI or the clock is not working.

## 3. First demo: no wires at all

Engine 0 sends on `P5`, engine 1 reads the same pin inside the chip.

```sh
python sw/compiler/smimage.py programs/uart_tx.sm uart_tx.json pin_line=P5 bit_rate=115200
python sw/compiler/smimage.py programs/uart_rx.sm uart_rx.json pin_in=P5 bit_rate=115200
```

Save as `loopback.py`:

```python
# loopback.py
import board
import protoemu

chip = board.connect()
tx, rx = chip.engine(0), chip.engine(1)
tx.load(protoemu.load_image("uart_tx.json"))
rx.load(protoemu.load_image("uart_rx.json"))
tx.start()                                  # first, so that the line is idle when the receiver starts
rx.start()
tx.send(b"loop!")
got = rx.read(5)                            # each byte arrives bit-reversed
print("received", bytes(sum((b >> i & 1) << (7 - i) for i in range(8)) for b in got))
```

```sh
python -m mpremote cp uart_tx.json uart_rx.json : + run loopback.py
```

Expect `received b'loop!'`.

## 4. One demo per protocol

For 4.1 to 4.5 use the page: `python sw/ui/app.py`, choose the program and the pins, **Make the files**, **Run on the
board**. Without the page, [using.md](using.md) shows the commands.

### 4.1 Serial (UART)

| Program | Wire | Then | Expect |
|---------|------|------|--------|
| `uart_tx`, TX = `P5` | `uo[2]` to a 3.3 V USB serial adapter's RX | open a terminal at 115200 8N1, run | `Hello from the protocol emulator` |
| `uart_rx`, RX = `P0` | adapter's TX to `ui[3]` | run, and type in the terminal within 10 seconds | `received b'...'` |

### 4.2 SPI master

`spi_master_mode0` with MOSI = `P5`, SCK = `P6`, CS = `P7`, MISO = `P0`. With one jumper from `uo[2]` (MOSI) to `ui[3]`
(MISO) the chip reads what it sends: expect `received [159]` (that is `0x9F`). With a flash chip on those pins instead,
`0x9F` asks for its ID, and `main.py` should send three more bytes to read it.

### 4.3 I2C

`i2c_master` with SDA = `P11`, SCL = `P12`; 4.7 kΩ pull-ups from `uio[0]` and `uio[1]` to 3.3 V. The demo reads register 0
of a device at address `0x48` (a TMP102 or LM75 temperature sensor): expect `read [.., ..]`. Edit the address in
`main.py` for another device. With nothing attached: `no answer`.

### 4.4 1-Wire

`onewire_master` with DQ = `P11`; 4.7 kΩ pull-up to 3.3 V; a DS18B20 temperature sensor. Expect `ROM code [40, ...]` (40 is
the DS18B20's family code). With nothing attached: `no device answered the reset`.

### 4.5 LED strip (WS2812)

`ws2812_tx` with data = `P5`; `uo[2]` to the strip's data input through a level shifter; the strip on its own supply,
grounds joined. Expect the first LED red and the second green.

### 4.6 CAN, on one wire

No transceiver: engine 0 sends and engine 1 receives on `P11`. One pull-up (1 kΩ to 3.3 V) on `uio[0]`, nothing else.

```sh
python sw/compiler/smimage.py programs/can_frame_tx.sm can_tx.json pin_line=P11 bit_rate=500000
python sw/compiler/smimage.py programs/can_frame_rx_var.sm can_rx.json pin_in=P11 bit_rate=500000
```

Save as `can_demo.py`:

```python
# can_demo.py
import board
import protoemu

chip = board.connect()
tx, rx = chip.engine(0), chip.engine(1)
tx.load(protoemu.load_image("can_tx.json"))
rx.load(protoemu.load_image("can_rx.json"))
rx.start()
tx.send(bytes([0x01, 0x12, 0x30, 0x34, 0xA0]))      # one data byte 0xA5 to identifier 0x123; queue BEFORE start
tx.start()
got = rx.read(5)
print("received", list(got))
print("result", list(tx.read(1)))
```

```sh
python -m mpremote cp can_tx.json can_rx.json : + run can_demo.py
```

Expect `received [18, 48, 129, 165, 1]` (165 is the data byte, the final 1 means the CRC was right) and `result [1]`:
sent, not acknowledged, because this receiver does not acknowledge.

**On a real bus** use a 3.3 V transceiver: TXD on a `uio` pin with `open_drain=0`, RXD on `pin_in`. Do not use a `uo` pin for
TXD: it is low while the engine is stopped, which holds the whole bus dominant.

### 4.7 Find out an unknown signal (the detector)

Read the warnings in section 1 first. Keep `ui[5]` low. Wire a 3.3 V UART adapter's TX to `uio[0]` (`P11`), set it to
115200 8N1, open the page (`python sw/ui/app.py`), press **Find out**, and send a few sentences while it listens.

Expect `KNOWN protocol (a stored signature matched, and the latest frames were all right): UART`, a bit rate near 115200, and then what you type coming out of
`P5` (`uo[2]`) as a UART at 115200. It needs about 25 characters to find the
settings, a pause, and 16 more to be sure; a single short word is not enough. A result that
starts with `GUESS` was set up from timing alone. The detector keeps running: reset the board or write 0 to register
`0x28` to stop it. **This demo has not been run anywhere**, not even in simulation from the repository.

### 4.8 USB low speed

A logic analyser only. The programs send and receive packet fragments; there is no line interface, no handshake timing
and no enumeration. **Do not plug these pins into a computer's USB port.**

## 5. If something is wrong

| Symptom | Look at |
|---------|---------|
| `chip has no design called ...` | the design is not on this board's chip, or has another name (`board.connect(project=...)`) |
| nothing received | grounds, the pin table above, and that nothing else drives that input |
| garbled text | baud rate at the other end; the FIFO fix (section 1) |
| `send timed out` | the engine is not started, or the program is waiting for the bus (missing pull-up) |
| bytes lost | `engine.status()["rx_overflow"]`: the 16-byte receive queue filled; read sooner |

## 6. Never run on hardware

* Everything: the board setup, the MicroPython library, the page's **Run on the board**, every demo here.
* The 60 MHz clock. The layout meets it on paper, also at the slow corner; see [verification.md](verification.md).
  If demos fail in odd ways, try `board.connect(clock_hz=30000000)` and halve every bit rate.
* Electrical behaviour: pad levels and speed, open drain with real pull-ups, noise and ringing.
* Every real device named above. The models in the tests were written in this project.
* The protocol detector (not run in simulation from the repository either).
