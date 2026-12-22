#!/bin/sh
# midi_tx and midi_rx are proved because they ARE the UART programs: this checks that the compiled tables are identical,
# so the proofs in ../uart_tx and ../uart_rx apply to them unchanged. (The bit rate is the tick period, which those
# proofs leave arbitrary.) Usage: ./run.sh
cd "$(dirname "$0")"
for pair in tx rx; do
  python ../../sw/compiler/smc.py ../../programs/uart_$pair.sm uart.vh || exit 1
  python ../../sw/compiler/smc.py ../../programs/midi_$pair.sm midi.vh || exit 1
  grep -v "^//" uart.vh > uart.table; grep -v "^//" midi.vh > midi.table
  cmp uart.table midi.table || { echo "midi_$pair differs from uart_$pair"; exit 1; }
  echo "midi_$pair: same table as uart_$pair"
done
rm -f uart.vh midi.vh uart.table midi.table
