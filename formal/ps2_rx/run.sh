#!/bin/sh
# Compile programs/ps2_rx.sm and prove the received bytes, the parity and stop checks and the recovery from a lost clock.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=ps2_rx_proof
PROG=../../programs/ps2_rx.sm
MDEPTH=240
. ../progkit/lib.sh

compile $PROG
prove
job cover cover 240 -DCOVER -DSPEC_ONLY; rc=$?; show cover; [ $rc = 0 ] || exit 1     # non-vacuity

# Mutants: parity not checked, seven data bits, the parity kept the wrong way round.
mutant 's/on in_high -> PARM;  else -> SKIP }/else -> PARM }/'
mutant '/state START/s/c0 = 8/c0 = 7/'
mutant 's/on rx_lsb -> NEXTO;  else -> NEXTE/on rx_lsb -> NEXTE;  else -> NEXTO/'
clean_mutants
