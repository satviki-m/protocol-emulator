# Programs: what each one does and does not do

Each is a file in `programs/` with a cocotb test in `test/test.py` (**tested**). Some also have a program proof on
the engine RTL (**proved**): UART receive and the SPI peripheral ([verification.md](verification.md)), and, in their own folders under `formal/`:
* `formal/ws2812`: the WS2812 and SK6812 waveform for every byte sequence, host timing and tick pattern.
* `formal/hc595`: every byte clocked MSB first, the data held while the clock is high, the latch only after the Nth byte.
* `formal/servo`: a pulse of exactly 521 + 2 x value ticks for every value, then 8209 ticks low.
* `formal/midi`: the MIDI tables are identical to the UART tables, so the UART proofs cover them.
* `formal/i2c_full`: every command of the I2C master against the pin rules (data bits, ACK and NACK, START and STOP,
  clock stretching, minimum clock times), for any behaviour of the bus.
* `formal/servo_rx`: one byte per pulse, equal to its length in ticks, for every waveform (levels of 3 ticks or more).
* `formal/nec_rx`: every result byte and frame marker, for every waveform (levels of 4 ticks or more) and threshold.
* `formal/dht_rx`: the start signal, every result byte and timeout marker, for every waveform (levels of 4 ticks or more).
* `formal/hc165`: the load pulse, 8 clock edges a byte and the bytes read, for every input waveform.
* `formal/i2s_tx`: the bit clock, word select and data bits for every byte sequence and host timing.
* `formal/onewire`: reset, slot and sample timing and the bytes read, for any behaviour of the bus.
* `formal/ps2_rx`: the parity and stop checks and the byte read for an in-spec device, and recovery to idle for any waveform.
* `formal/lin_tx`: the break, the delimiter and every data byte on the wire.
* `formal/dmx_tx`: the break, the mark after break and every slot.
* `formal/swd`: the clock, the bits written and the bits read, for any target.
* `formal/i2s_rx`: the bit clock, word select and bytes read, for every data waveform.
A broken copy of the program counts as caught only with a counterexample from reset (`formal/progkit`).
* `formal/spi_modes`: SPI modes 1 to 3, master and peripheral, each against the rules of its mode.
* `formal/uart_tx_frames`: the parity and the two-stop-bit frames for every byte sequence, host timing and tick pattern.
* `formal/uart_rx_parity`: which bytes are delivered and which are dropped, for every waveform, even and odd parity.
* `formal/spi_long`: chip select, clock and data of messages of any length, in all four modes.
* `formal/ps2_tx`: both lines, every bit and the acknowledge, for any device within the protocol's clock timing.

CI runs these twenty-one in the `program-proofs` job of `formal.yaml`. The other programs have no proof.
The details of the wiring and of the host bytes are in each file's header.

**UART receive** (`uart_rx.sm`)
* Supported (**tested**; the sampling instants and delivery are **proved**): 8N1, 8 ticks per bit, back-to-back frames, sender about 3 % fast or slow, short start glitches ignored.
  A bad stop bit drops the byte and pulls the `line` pin low until the next good start bit.
* Not supported: other word lengths than 8, more than one sample per bit, an error report in the receive FIFO. Bytes
  arrive bit-reversed.

**UART with parity or two stop bits** (`uart_tx_parity.sm`, `uart_rx_parity.sm`, `uart_tx_2stop.sm`)
* Supported (**proved**, **tested**): 8 data bits with an even or odd parity bit, and 8 data bits with two stop bits (`uart_rx`
  receives those). A byte with wrong parity or a bad stop bit is dropped and pulls the `line` pin low until the next good
  start bit. The host chooses the parity with the CRC settings.
* Not supported: parity together with two stop bits when sending, 7 or 9 data bits. The bytes for `uart_tx_parity` are given
  bit-reversed.

**SPI master** (`spi_master_mode0.sm` to `spi_master_mode3.sm`)
* Supported (**proved**, **tested**): all four modes, 8 bits MSB first, full duplex, chip select around every byte.
* Not supported: chip select held over several bytes (the next program does that), other word lengths.

**SPI master, long messages** (`spi_master_long_mode0.sm` to `spi_master_long_mode3.sm`)
* Supported (**proved**, **tested**): messages of any length with chip select low from the first byte to the end, full
  duplex. The host sends them in pieces of 1 to 15 bytes; between pieces the clock rests.
* Not supported: more than one chip select per engine. For several devices use outside wiring, or load other pins.

**SPI peripheral** (`spi_peripheral_mode0.sm` to `spi_peripheral_mode3.sm`)
* Supported (**proved** at the engine's inputs, **tested** at the pins): all four modes, one program each, 8 bits MSB first, full duplex (reply bytes
  from the transmit FIFO, 0x00 when empty), SCK half period of at least 4 ticks plus 2 clocks of pin synchronizer.
* Chip select (**tested**; setting `pin_select`, register `0x27`, optional): while the pin is high the engine is held in
  reset, so that each message starts on a byte boundary, and MISO is released. A byte the master cuts short is dropped. The proofs are about
  the program while it is selected.
* Not supported: words that are not 8 bits.

**USB low-speed host** (`usb_ls_host.sm`, 26 states)
* Supported (**tested** against a model device): whole SETUP, OUT and IN transactions on one engine. The host queues a
  transaction at once; the engine sends the packets, receives the reply and, after a good CRC16, sends the queued ACK 2 to
  7.5 bit times later. Nothing is acknowledged after a NAK, a damaged packet or silence (timeout after 18 bit times).
  Keep-alive too. On engine 0 a whole transaction fits the queue, and so do several IN transactions in a row; a SETUP or
  OUT must be the last of its batch, because the engine stops after a handshake until the queue is empty. `sw/host/usb_ls.py` builds the commands and reads the replies.
* Not supported: the device side, data toggle and retries (host software), detecting that a device was plugged in. On
  engine 1, with its 8-byte queue, only an IN fits. The outputs need the same outside circuit as below.

**10BASE-T Ethernet transmit** (`eth_10base_t_tx.sm`, 23 states)
* Supported (**tested**, every half bit): link pulses, and frames with preamble, Manchester code at exactly 6 clocks a bit,
  and the end-of-frame pulse, on a complementary pair of pins. The host works out the CRC-32.
* Whole frames, 46 to 1500 data bytes: the host stops engine 0, queues the frame and starts it, because the host link is
  slower than the wire. `sw/host/ethernet.py` makes the bytes. Engine 1 can only send link pulses.
* Not supported: receiving, collision detection, auto-negotiation. Never tried on a real transformer or switch.

**USB low-speed transmit** (`usb_ls_packet_tx.sm`, `usb_ls_token_tx_eop.sm`)
* Supported (**tested**): DATA packets with 0 to 8 bytes (CRC16, bit stuffing) and handshakes in one program; tokens (CRC5) in the
  other; both end with SE0 SE0 J. CRC16 needs the engine's CRC registers set by the host.
* Outputs are the D- level, an SE0 flag and a driver enable. Two differential pins need a transceiver with a force-SE0
  input or two gates: the chip cannot drive the complement of an NRZI line by itself.
* Not supported: automatic replies to the host's packets, retries, data toggle, keep-alive, suspend. Loading another
  program means disabling the engine, so tokens and data packets are not available at the same time on one engine.

**CAN transmit and receive** (`can_frame_tx.sm`, `can_frame_rx_var.sm`, `can_frame_rx_ack.sm`): limits found by the tests
* **Not a fully compliant CAN node**: it has no error counters, no error-passive or bus-off state, and does not raise an
  error flag by itself.
* The transmitter (**proved**, **tested**) starts a frame only after 11 recessive bits. On engine 0, frames can be queued at
  any time, and one that loses arbitration is reported (2) and sent again by itself until it gets through (0) or nobody
  acknowledges it (1). A frame without an acknowledge is not repeated. On engine 1 a lost frame is thrown away and the host
  queues it again; queue frames there while the engine is stopped.
* The receiver flags a stuffing error in its status byte but does not abort the frame, so after such an error the bytes
  delivered can be wrong in content and number.
* The receiver handles remote frames and DLC 9 to 15, and waits for 6 recessive bit times after each frame. It takes
  standard (11-bit identifier) frames only and does not drive the ACK slot.
* `can_frame_rx_ack` is the same receiver, 28 states, and it acknowledges: after the CRC delimiter it pulls the ACK slot
  dominant for one bit time when the CRC is good (`crc_ok`) and no stuffing error was seen (`stuff_error`), and leaves it
  recessive otherwise. Once a stuffing error has been seen it stops at the CRC field and sends its status byte at once.
  `line` drives the bus: open drain with the input on the same pin, or a transceiver's TXD with the input on RXD. **Proved**
  (formal/can_rx_ack): the ACK is exactly one bit time, from the 3rd tick after the delimiter's sample, only for good
  frames and for every good frame; with 8-tick bits that is the ACK slot, one tick late. It does not look at the
  delimiter's level. **Tested**: two engines on one
  wired-AND bus, where `can_frame_tx` reports the frame acknowledged, and model frames where a flipped CRC bit gets no
  ACK. It sends no error frame and does not check the end of frame.

**CAN error frames** (`can_error_frame.sm`)
* Supported (**tested**): reports a 6-bit dominant flag followed by an 8-bit recessive delimiter; sends an active error flag when
  the host writes a byte. Can share the bus with a receiver or transmitter on the other engine.
* Not supported: raising a flag on a stuff, CRC, form or bit error (the `crc_ok` and `stuff_error` conditions exist,
  but no program raises a flag with them yet, and the host is too slow to do it in time), error counters, error-passive and bus-off states. Overload frames look like error
  frames.

**WS2812 LED strip** (`ws2812_tx.sm`)
* Supported (**tested**): 0.4 us / 0.8 us high pulses with a 1.2 us bit at 60 MHz, any number of bytes as long as the host keeps the
  transmit FIFO fed.
* Not supported: timing of the latch gap (the host waits), RGBW-specific handling (it is just bytes), reading back.

**I2C master with reads** (`i2c_master.sm`)
* Supported (**proved** at the pins, **tested** against a model device): the host builds transactions from START, write,
  read with ACK or NACK, and STOP, so any number of bytes, repeated START and register reads work; clock stretching is
  honoured. Up to 390 kHz with every fast-mode time limit kept. At 100 kHz with a device that stretches the clock, set 90
  kHz: the high time after stretching is otherwise 3.7 us, 4 are asked for.
* Not supported: arbitration, stopping by itself on a NACK. It uses all 32 states. `i2c_master_write1` and
  `i2c_master_arb` also have proofs. After losing arbitration, `i2c_master_arb` starts the next queued byte at once: it
  does not wait for the winner's STOP and it has no clock synchronisation, so the host must wait for a free bus.

**I2C target, writes only** (`i2c_target.sm`, 18 states)
* Supported (**proved**, formal/i2c_target, and **tested** against a master in the testbench): START, the address byte sampled on SCL rising edges, an
  ACK when the received byte matches MATCH under MASK (the `rx_match` condition; MATCH = address << 1, MASK = 0xFE) and
  R/W is 0, then each data byte pushed to the host and acknowledged, until STOP; a repeated START begins a new address
  byte. Another address, or a read from this one, gets no ACK and the target stays off the bus.
* SDA is the first input and `line` on the same pin (open drain, P11..P18); SCL is the second input. Every state is
  dwell 0. Proved when each SCL level lasts 4 ticks or more, SDA is steady for the 2 ticks before SCL rises, SCL stays
  high for the tick after a START and the bus is free for the 3 ticks before one. I2C's minimum data setup time (100 ns
  at 400 kHz) then needs a tick under 50 ns: the preset uses 33 ns (2 clocks). With the earlier 0.1 us, a master changing
  SDA 100 ns before SCL rises could make a data bit of another device's transfer look like a START and this address
  (shown by `test_i2c_target_minimum_setup`).
* Not supported: reads (answering them needs the host to queue bytes in time), clock stretching, 10-bit addresses,
  general call, a repeated START or STOP inside the address byte.

**1-Wire master** (`onewire_master.sm`)
* Supported: standard-speed reset with presence detect, byte exchange, single time slots (for a ROM search).
* A reset reports no device if the bus is still low 480 us after release (stuck or shorted bus).
* Not supported: overdrive speed, strong pull-up for parasite power, CRC-8. Read bytes arrive bit-reversed.

**PS/2 receive** (`ps2_rx.sm`)
* Supported: frames from a keyboard or mouse at 10 to 16.7 kHz; a frame with wrong parity, a bad stop bit or a stopped
  clock is dropped and the receiver stays aligned.
* Not supported: clock inhibit. Bytes arrive bit-reversed.

**PS/2 transmit** (`ps2_tx.sm`)
* Supported (**proved**, **tested** against a model device): one command byte with its parity to a keyboard or mouse, and
  whether the device acknowledged it. `ps2_rx` on the other engine receives the reply.
* Not supported: a timeout. A device that never answers leaves the engine waiting: the host stops it.

**DALI transmit, Manchester code** (`dali_tx.sm`)
* Supported: 16-bit forward frames at 1200 bit/s with stop condition and settling time. Uses a second pin as a
  scratch bit (leave it unconnected).
* Not supported: backward frames, collision detection, frames of other lengths.

**MIDI** (`midi_tx.sm`, `midi_rx.sm`)
* Supported: 31250 bit/s 8N1 in both directions (the UART programs under their own names, so the host tools know the
  speed), one engine each.
* Not supported: any message parsing. Received bytes arrive bit-reversed.

**DMX512 transmit** (`dmx_tx.sm`)
* Supported: BREAK, mark-after-break, start code and up to 512 slots, 8N2 at 250 kbit/s; the host sends the packet in
  chunks of 1 to 15 slots.
* Not supported: receiving, RDM; the host keeps to the minimum packet time.

**NEC infrared transmit** (`nec_tx.sm`)
* Supported: the 38 kHz carrier, leader, data bytes and final burst on one engine. Uses a second pin as a scratch bit.
  The leader is 9.3 ms (nominal 9).
* Not supported: repeat codes, the frame period (the host waits).

**JTAG controller** (`jtag_master.sm`)
* Supported: any TAP navigation (TMS bit strings) and register shifts of any length in pieces of up to 8 bits, with
  TDO read back.
* Not supported: TRST, SWD. Read bits arrive first-bit-on-top in the result byte.

**RC servo** (`servo_tx.sm`)
* Supported (**tested**): 1 to 2 ms pulses in 256 steps, one host byte per frame, about 58 frames a second.
* Not supported: holding a position without the host, more than one servo per engine.

**Shift-register outputs** (`hc595_tx.sm`)
* Supported (**tested**): 74HC595 chains of 1 to 15 bytes per update, latched after the last byte. Through a 595 this also
  drives a character LCD (HD44780, tested against a model) and other parallel parts; an LCD with an I2C backpack uses
  `i2c_master` instead. The host forms the LCD's nibbles and waits out its instruction times.
* Not supported: an HD44780 wired directly (it needs at least 6 outputs; an engine has 3).

**Shift-register inputs** (`hc165_rx.sm`)
* Supported (**tested**): 74HC165 chains of 1 to 15 chips, all inputs loaded together.
* Not supported: reading on its own (the host asks each time); longer than 8 chips needs the host to read while it runs.

**SK6812 LED strip** (`sk6812_tx.sm`)
* Supported (**tested**): 0.3 us / 0.6 us high pulses with 0.83 us / 0.53 us low, RGB or RGBW.
* Not supported: WS2811 at 400 kHz (needs its own dwell times; not written).

**LIN master** (`lin_tx.sm`)
* Supported (**tested**): break, delimiter, sync, identifier, data and checksum at any LIN bit rate. Responses are
  received by `uart_rx` on the other engine, which drops the break.
* Not supported: answering as a slave (the host is too slow to start the response), identifier parity and checksum
  in hardware, break detection as a reported event.

**Manchester / DALI receive** (`manchester_rx.sm`)
* Supported (**tested**): frames of whole bytes, resynchronised on every bit, sender up to 10 % fast or slow; a frame
  with another number of bits is marked. Receives DALI backward and forward frames.
* Not supported: 10BASE-T (at 6 clocks per bit the engine can send it, not receive it), a separate frame-start marker.

**SWD host** (`swd_master.sm`)
* Supported (**tested** against a model target): any sequence of bit writes and reads up to the host's needs: line reset,
  the switch from JTAG, DP and AP transfers. Needs one resistor between `line` and SWDIO.
* Not supported: whole transfers in hardware (they need about 49 states, more than the 32 there are), so acknowledge,
  parity and retries are host software and each piece costs an SPI round trip.

**I2S transmit** (`i2s_tx.sm`)
* Supported (**tested**): 16-bit stereo master at 46.875 kHz (other rates by the tick period), an even bit clock.
* Not supported: 24 or 32-bit slots, a master clock output, slave mode. The host must keep the FIFO fed.

**I2S receive** (`i2s_rx.sm`)
* Supported (**tested**): 16-bit stereo master for a microphone or ADC, 45.45 kHz (the bit clock pauses one tick after each byte).
* Not supported: 24 or 32-bit slots (most MEMS microphones ask for 64 clocks a frame), slave mode, a gap-free bit clock
  (2 extra ticks at each byte). Overrun loses the frame alignment.

The next three use the pulse-width timer. The host library sets its registers from the settings `pulse_long`,
`pulse_timeout` and `pulse_rx` (the presets carry the values; `key=value` settings override them).

**Servo / PWM input** (`servo_rx.sm`)
* Supported (**tested**): the width of every high pulse, one byte each, in ticks (8 us: a 1 to 2 ms servo pulse reads 125
  to 250), up to 255.
* Not supported: the period or duty cycle of a signal (only high times), pulses under 3 ticks, widths over 255 ticks.

**NEC infrared receive** (`nec_rx.sm`)
* Supported (**tested**, timing 15 % off either way): NEC frames from a receiver module, repeat codes, short noise bursts
  ignored, a damaged length reported.
* Not supported: other remote-control codes (RC5, Sony), checking the inverted bytes (the host does that).

**DHT11 / DHT22 temperature and humidity** (`dht_rx.sm`)
* Supported (**tested** against a model sensor): the 20 ms start signal, the 40 bits, no answer or a cut-off answer
  reported by a short result.
* Not supported: checking the checksum (the host does that), waiting out the sensor's 1 to 2 s between readings.

## At the same time

The limit is the **two engines** and the pins: two independent channels, for example a full-duplex UART, or an I2C bus
and a serial log. A bus (I2C, 1-Wire, SPI with chip selects) serves many devices on one engine. A program's table and the
wiring are described in the comment at the top of its file in [`programs/`](../programs/).
