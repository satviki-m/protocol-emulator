#!/bin/sh
# Compile programs/dmx_tx.sm and prove the break, the mark after break and the slots on the wire.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=dmx_tx_proof
PROG=../../programs/dmx_tx.sm
MDEPTH=420
. ../progkit/lib.sh

compile $PROG
prove
cover 120

# Mutants: a short break, a short mark after break, one stop bit, seven data bits, the bits MSB first.
mutant '/state BRK /s/c0 = 11/c0 = 10/' "-DTXV=8'h00"
mutant '/state MAB/s/dwell 31/dwell 30/' "-DTXV=8'h00"
mutant '/state STOP/s/dwell 15/dwell 7/' "-DTXV=8'h01"
mutant '/state START/s/c0 = 8/c0 = 7/' "-DTXV=8'h01"
mutant 's/shift_out;/shift_out_msb;/' "-DTXV=8'h01"
clean_mutants
