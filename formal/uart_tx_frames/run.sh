#!/bin/sh
# Prove every bit that programs/uart_tx_2stop.sm and programs/uart_tx_parity.sm put on the wire.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=uart_frame_proof
EXTRA=variant.vh
MDEPTH=110
. ../progkit/lib.sh

echo "localparam PARITY = 0;" > variant.vh
PROG=../../programs/uart_tx_2stop.sm
compile $PROG
prove
cover 100
# Mutants: one stop bit, seven data bits, the bits MSB first.
mutant '/state STOP/s/dwell 15/dwell 7/'
mutant '/state START/s/c0 = 8/c0 = 7/'
mutant 's/shift_out;/shift_out_msb;/'

echo "localparam PARITY = 1;" > variant.vh
PROG=../../programs/uart_tx_parity.sm
compile $PROG
prove
cover 100
# Mutants: seven data bits, data that is not counted, another data bit in place of the parity, half a parity bit.
mutant '/state START/s/c0 = 8/c0 = 7/'
mutant 's/send_data;/shift_out_msb;/'
mutant 's/send_crc;/send_data;/'
mutant '/state PARITY/s/dwell 7/dwell 3/'
clean_mutants
