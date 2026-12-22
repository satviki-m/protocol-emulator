#!/bin/sh
# Prove the WS2812 and SK6812 programs against one monitor (phases of 24/24/24 and of 18/18/32 ticks).
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=ws2812_proof
PROG=../../programs/ws2812_tx.sm
EXTRA=phase.vh
MDEPTH=600
. ../progkit/lib.sh

for job_of in ws2812_tx:24:24 sk6812_tx:18:32; do
  PROG=../../programs/${job_of%%:*}.sm
  times=${job_of#*:}
  printf '`define PHASE 7\047d%s\n`define LOWT 7\047d%s\n' ${times%:*} ${times#*:} > phase.vh
  compile $PROG
  prove
  cover 600                                     # a whole byte and the start of the next one are reachable
done

# Mutants: seven bits, a phase one tick long, the bits LSB first.
mutant 's/c0 = 8/c0 = 7/'
mutant '/state HIGH/s/dwell 23/dwell 24/;/state HIGH/s/dwell 17/dwell 18/'    # the last program's (SK6812) is what runs
mutant 's/shift_out_msb/shift_out/'
clean_mutants
