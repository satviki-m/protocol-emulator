#!/bin/sh
# Compile programs/ps2_tx.sm and prove both lines and the acknowledge, for any device within the protocol's clock timing.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=ps2_tx_proof
PROG=../../programs/ps2_tx.sm
MDEPTH=330
. ../progkit/lib.sh

compile $PROG
prove
cover 330

# Mutants: CLOCK held too short, no start bit, MSB first, the last bit missing, the acknowledge not read.
mutant '/state HOLD2/s/dwell 31/dwell 3/'
mutant '/state START/s/ pins line=0;//'
mutant 's/shift_out;/shift_out_msb;/'
mutant '/state LAST/s/c0 = 2/c0 = 1/'
mutant 's/ sample;//'
clean_mutants
