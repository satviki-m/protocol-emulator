#!/bin/sh
# Compile programs/servo_tx.sm and prove the pulse width for every value. (No cover trace: a frame is thousands of
# ticks long. The mutants show that the assertions are reached.)
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=servo_proof
PROG=../../programs/servo_tx.sm
MDEPTH=700
. ../progkit/lib.sh

compile $PROG
prove

# Mutants: a coarse step one tick short, three shifts instead of four, a shorter base millisecond.
mutant '/state C2 /s/dwell 30/dwell 29/'
mutant '/state S4/s/shift_out;//'
mutant '/state BASEW/s/dwell 31/dwell 30/'
clean_mutants
