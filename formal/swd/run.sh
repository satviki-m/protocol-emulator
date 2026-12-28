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

# Mutants: written MSB first, a written bit not counted, the direction decision inverted (in D1, in D0), read bits not sampled,
# SWDIO never driven for a write, SWDIO left driven after a write.
mutant 's/shift_out;/shift_out_msb;/' "-DTXV=8'h01"
mutant '/state WH/s/c1--;/ /' "-DTXV=8'h01"
mutant 's/on arb_lost -> WW;  else -> RDS/on arb_lost -> RDS;  else -> WW/' "-DTXV=8'h81"   # D1: needs rx[0] = 1, left by a read
mutant 's/on arb_lost -> RDS;  else -> WW/on arb_lost -> WW;  else -> RDS/' "-DTXV=8'h01"   # D0
mutant '/state RH/s/sample;//' "-DTXV=8'h83"
mutant 's/pins sck=0 line=0; shift_out;/pins sck=0; shift_out;/' "-DTXV=8'h01"
mutant 's/pins sck=0 line=z;/pins sck=0;/' "-DTXV=8'h01"
clean_mutants
