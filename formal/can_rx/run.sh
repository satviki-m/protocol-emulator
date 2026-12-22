#!/bin/sh
# Compile programs/can_frame_rx_var.sm and prove where in the frame it delivers each byte. Usage: ./run.sh [SBY_BIN]
set -e
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/can_frame_rx_var.sm
python ../../sw/compiler/smc.py $PROG table.vh
$SBY -f can_rx.sby
# progress: a whole frame must go through (the assertions alone hold for a program that does nothing)
python ../can_vector.py vector.vh
$SBY -f can_rx_cover.sby

# The proof must fail for a broken program (otherwise it proves nothing). Two mutants: a third field one bit too long,
# and a data byte counter that is not decremented.
for edit in 's/push; c0 = 3;/push; c0 = 4;/' 's/push; c1--; c0 = 8;/push; c0 = 8;/'; do
  sed "$edit" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $edit"; exit 1; fi
  python ../../sw/compiler/smc.py mutant.sm table.vh
  if $SBY -f can_rx.sby > mutant.log 2>&1; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected: $edit"
done
rm -f mutant.sm
python ../../sw/compiler/smc.py $PROG table.vh
