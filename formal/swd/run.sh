#!/bin/sh
# Compile programs/swd_master.sm and prove the clock, the bits driven and the bits read.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=swd_proof
PROG=../../programs/swd_master.sm
MDEPTH=120
. ../progkit/lib.sh

compile $PROG
prove
cover 60

# Mutants: written MSB first, a written bit not counted, the direction bit inverted, read bits not sampled.
mutant 's/shift_out;/shift_out_msb;/' "-DTXV=8'h01"
mutant '/state WH/s/c1--;/ /' "-DTXV=8'h01"
mutant 's/on in2_high -> RDS;  else -> WW/on in2_high -> WW;  else -> RDS/' "-DTXV=8'h01"
mutant '/state RH/s/sample;//' "-DTXV=8'h83"
clean_mutants
