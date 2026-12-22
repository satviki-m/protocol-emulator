#!/bin/sh
# Compile programs/i2s_rx.sm and prove the bit clock, the word select and the bytes read.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=i2s_rx_proof
PROG=../../programs/i2s_rx.sm
MDEPTH=300
. ../progkit/lib.sh

compile $PROG
prove
cover 150

# Mutants: the word select not changed, seven bits in the first byte, the last bit of a word not sampled.
mutant '/state ZL/s/cs=1/cs=0/'
mutant '/state START/s/c0 = 8/c0 = 7/'
mutant '/state ZH/s/sample;//'
clean_mutants
