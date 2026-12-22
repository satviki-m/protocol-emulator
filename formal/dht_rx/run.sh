#!/bin/sh
# Compile programs/dht_rx.sm and prove the start signal, the bytes and the markers for every waveform.
# (No cover trace: a reading is thousands of ticks long. The induction case analysis has every state.)
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=dht_rx_proof
PROG=../../programs/dht_rx.sm
MDEPTH=210
CONNECT='connect -set s_q \dut.miso_q
connect -set s_t \dut.timer
connect -set s_w \dut.width'
. ../progkit/lib.sh

compile $PROG
prove

# Mutants: a reading is thousands of ticks long, so they are searched for on a copy of the program with the 20 ms start
# signal cut to 35 ticks (the monitor is told the same). That copy itself has no counterexample.
sed 's/c1 = 10;/c1 = 1;/; /state OUTER/,+1s/c0 = 0;/c0 = 1;/' $PROG > short.sm
PROG=short.sm
compile $PROG
job control bmc $MDEPTH -DSPEC_ONLY; rc=$?; show control; [ $rc = 0 ] || exit 1
mutant '/state ACKL/s/c0 = 8/c0 = 7/'
mutant 's/dwell 0; sample; c0--;/dwell 0; c0--;/'
mutant '/state REL /s/pins line=1; //'
clean_mutants
rm -f short.sm control.sby; rm -rf control
