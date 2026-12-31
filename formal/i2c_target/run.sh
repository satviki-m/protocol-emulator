#!/bin/sh
# Compile programs/i2c_target.sm and prove when it pulls SDA, that it acknowledges, and the bytes it pushes.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=i2c_target_proof
PROG=../../programs/i2c_target.sm
MDEPTH=520
. ../progkit/lib.sh

compile $PROG
prove
job cover cover 520 -DCOVER -DSPEC_ONLY; rc=$?; show cover; [ $rc = 0 ] || exit 1     # non-vacuity

# Mutants (each must give a counterexample on the scripted traffic): a read acknowledged, any address acknowledged,
# SDA never released after an ACK, a 7-bit address, 7-bit data bytes, a data byte not pushed, a STOP not noticed,
# the address bit sampled while SCL is low.
mutant 's/on rx_lsb -> IDLE;  on rx_match -> ACK;  else -> IDLE/on rx_match -> ACK;  else -> IDLE/'
mutant 's/on rx_lsb -> IDLE;  on rx_match -> ACK;  else -> IDLE/on rx_lsb -> IDLE;  else -> ACK/'
mutant 's/state REL   { dwell 0; pins line=1; c0 = 8;/state REL   { dwell 0; c0 = 8;/'
mutant '/state S0/s/c0 = 8/c0 = 7/'
mutant '/state REL/s/c0 = 8/c0 = 7/'
mutant '/state DP/s/push;//'
mutant 's/on in2_low -> DF;  on in_high -> IDLE;  else -> DH0/on in2_low -> DF;  else -> DH0/'
mutant 's/on in2_high -> AS;  else -> AL/on in2_low -> AS;  else -> AL/'
clean_mutants
