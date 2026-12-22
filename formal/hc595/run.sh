#!/bin/sh
# Compile programs/hc595_tx.sm and prove the clock, data and latch behaviour.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=hc595_proof
PROG=../../programs/hc595_tx.sm
MDEPTH=120
. ../progkit/lib.sh

compile $PROG
prove
cover 120

# Mutants: LSB first, seven bits after the first byte, the latch one byte early, the data changed with the clock high.
mutant 's/shift_out_msb/shift_out/'
mutant '/state PULL/s/c0 = 8/c0 = 7/'
mutant 's/on c1_zero -> LATCH;  else -> NEXT/on c1_zero -> NEXT;  else -> LATCH/'
mutant '/state CLK/s/pins sck=1;/pins sck=1; shift_out_msb;/'
clean_mutants
