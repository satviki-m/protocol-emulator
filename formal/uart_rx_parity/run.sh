#!/bin/sh
# Compile programs/uart_rx_parity.sm and prove which bytes it delivers and which it drops.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=uart_rx_parity_proof
PROG=../../programs/uart_rx_parity.sm
MDEPTH=100
. ../progkit/lib.sh

compile $PROG
prove
cover 100

# Mutants: the parity the wrong way round, seven data bits, the stop bit ignored, no wait for the stop bit after wrong parity.
mutant 's/on crc_ok -> ZERO;  else -> ONE/on crc_ok -> ONE;  else -> ZERO/'
mutant '/state WAIT/s/c0 = 8/c0 = 7/'
mutant 's/on in_high -> PUSH;  else -> ERR/on in_high -> PUSH;  else -> PUSH/'
mutant '/state BAD/s/dwell 6/dwell 0/'
clean_mutants
