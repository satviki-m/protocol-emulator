#!/bin/sh
# Compile programs/lin_tx.sm and prove the break, the delimiter and the bytes on the wire.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=lin_tx_proof
PROG=../../programs/lin_tx.sm
MDEPTH=200
. ../progkit/lib.sh

compile $PROG
prove
cover 120

# Mutants: a break one bit short, a short delimiter, seven data bits, the bits MSB first, the byte count not counted.
mutant '/state BRK /s/c0 = 14/c0 = 13/' "-DTXV=8'h00"
mutant '/state DEL/s/dwell 15/dwell 14/' "-DTXV=8'h00"
mutant '/state LOAD/s/c0 = 8/c0 = 7/' "-DTXV=8'h01"
mutant 's/shift_out;/shift_out_msb;/' "-DTXV=8'h01"
mutant '/state STOP/s/c1--;/ /' "-DTXV=8'h01"
clean_mutants
