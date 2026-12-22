#!/bin/sh
# Compile programs/onewire_master.sm and prove the slot and reset timing and the bytes read, for any bus behaviour.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=onewire_proof
PROG=../../programs/onewire_master.sm
MDEPTH=600
. ../progkit/lib.sh

compile $PROG
prove
cover 30

# Mutants: a short reset pulse, the presence result inverted, a stuck bus taken for a device, the slot released late,
# seven bits to a byte.
mutant '/state RL /s/dwell 15/dwell 14/' "-DTXV=8'h00"
mutant 's/on rx_lsb -> CODE;  else -> ONE/on rx_lsb -> ONE;  else -> CODE/' "-DTXV=8'h00"
mutant 's/on in_low -> CODE;  //' "-DTXV=8'h00"
mutant '/state SMP /s/dwell 7/dwell 8/' "-DTXV=8'h02"
mutant '/state BY /s/c0 = 8/c0 = 7/' "-DTXV=8'h01"
clean_mutants
