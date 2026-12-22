#!/bin/sh
# Compile programs/can_frame_tx.sm and prove every bit it puts on the wire. Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/can_frame_tx.sm
python ../../sw/compiler/smc.py $PROG table.vh || exit 1
$SBY -f can_tx.sby || exit 1
# progress: a whole frame must go through (the assertions alone hold for a program that does nothing)
python ../can_vector.py vector.vh || exit 1
$SBY -f can_tx_cover.sby || exit 1

# The proof must not go through for a broken program. Two mutants: a header field that forgets one stuff bit, and a
# data byte that is one bit short.
for edit in 's/on stuff_due -> H_ST;  on c0_zero -> HL;/on c0_zero -> HL;/' 's/send_data; c0 = 6;/send_data; c0 = 5;/'; do
  sed "$edit" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $edit"; exit 1; fi
  python ../../sw/compiler/smc.py mutant.sm table.vh || exit 1
  if $SBY -f can_tx.sby > mutant.log 2>&1; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected: $edit"
done
rm -f mutant.sm
python ../../sw/compiler/smc.py $PROG table.vh
