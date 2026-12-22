#!/bin/sh
# Compile programs/nec_rx.sm and prove the decoded bytes and markers for every waveform.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=nec_rx_proof
PROG=../../programs/nec_rx.sm
MDEPTH=210
CONNECT='connect -set s_q \dut.miso_q
connect -set s_t \dut.timer
connect -set s_w \dut.width'
. ../progkit/lib.sh

compile $PROG
prove
cover 60

# Mutants: seven bits to a byte, no noise filter on the leader, a bit never sampled.
mutant '/state LSPACE/s/c0 = 8/c0 = 7/'
mutant 's/on long_pulse -> LSPACE;  else -> IDLE/else -> LSPACE/'
mutant 's/dwell 0; sample; c0--;/dwell 0; c0--;/'
clean_mutants
