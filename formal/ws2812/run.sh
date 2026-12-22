#!/bin/sh
# Prove the WS2812 and SK6812 programs against one monitor (phase of 24 and of 18 ticks).
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=ws2812_proof
PROG=../../programs/ws2812_tx.sm
EXTRA=phase.vh
MDEPTH=600
. ../progkit/lib.sh

for job_of in ws2812_tx:24 sk6812_tx:18; do
  PROG=../../programs/${job_of%:*}.sm
  printf '`define PHASE 7\047d%s\n' ${job_of#*:} > phase.vh
  compile $PROG
  prove
  cover 600                                     # a whole byte and the start of the next one are reachable
done

# Mutants: seven bits, a phase one tick long, the bits LSB first.
mutant 's/c0 = 8/c0 = 7/'
mutant '/state HIGH/s/dwell 23/dwell 24/;/state HIGH/s/dwell 17/dwell 18/'
mutant 's/shift_out_msb/shift_out/'
clean_mutants
