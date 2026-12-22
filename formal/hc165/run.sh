#!/bin/sh
# Compile programs/hc165_rx.sm and prove the load pulse, the clock and the bytes read.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=hc165_proof
PROG=../../programs/hc165_rx.sm
MDEPTH=90
. ../progkit/lib.sh

compile $PROG
prove
cover 60

# Mutants: seven bits to a byte, a short load pulse, the input sampled after the clock edge.
mutant '/state REL /s/c0 = 8/c0 = 7/'
mutant '/state LOAD/s/dwell 3/dwell 2/'
mutant '/state SMP /s/sample; //; /state CLK /s/pins sck=1;/pins sck=1; sample;/'
clean_mutants
