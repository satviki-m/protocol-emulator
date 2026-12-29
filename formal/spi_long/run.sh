#!/bin/sh
# Prove programs/spi_master_long_mode0.sm to mode3.sm: chip select over a whole message, the clock, both data directions.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=spi_long_proof
EXTRA=variant.vh
MDEPTH=170
. ../progkit/lib.sh

for mode in 0 1 2 3; do
  echo "mode $mode"
  echo "localparam CPOL = 1'd$((mode / 2)), CPHA = 1'd$((mode % 2));" > variant.vh
  PROG=../../programs/spi_master_long_mode$mode.sm
  compile $PROG
  prove
  cover 170
  # Mutants: seven bits, LSB first, nothing sampled, chip select up between chunks, bytes of a chunk not counted.
  mutant '/state LOAD/s/c0 = 8/c0 = 7/'
  mutant 's/shift_out_msb;/shift_out;/'
  mutant 's/ sample;//'
  mutant '/state NEXT/s/dwell 0;/dwell 0; pins cs=1;/'
  mutant 's/push; c1--;/push;/'
done
clean_mutants
