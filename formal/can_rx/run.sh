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

# The proof must fail for a broken program (otherwise it proves nothing). Three mutants: a third field one bit too long,
# a data byte counter that is not decremented, and data and remote frames taken for each other.
for edit in 's/push; c0 = 3;/push; c0 = 4;/' 's/push; c1--; c0 = 8;/push; c0 = 8;/' \
            's/on rx_lsb -> RB;  else -> DB/on rx_lsb -> DB;  else -> RB/'; do
  sed "$edit" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $edit"; exit 1; fi
  python ../../sw/compiler/smc.py mutant.sm table.vh
  if $SBY -f can_rx.sby > mutant.log 2>&1; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $edit"; exit 1; }
  # UNKNOWN only says the induction step broke. The scripted frame runs from reset, so failing on it is a real
  # counterexample: the frame never completes (cover), or an assertion fails on the way (bmc; cover mode skips them).
  if $SBY -f can_rx_cover.sby > mutant.log 2>&1; then
    sed 's/^mode cover/mode bmc/' can_rx_cover.sby > mutant_bmc.sby
    if $SBY -f mutant_bmc.sby > mutant.log 2>&1; then echo "mutant passes the scripted frame: $edit"; exit 1; fi
  fi
  grep -q "Assert failed\|Unreached cover" mutant.log || { echo "mutant run on the frame did not finish: $edit"; exit 1; }
  echo "mutant rejected, with a counterexample: $edit"
done
rm -rf mutant.sm mutant_bmc*
python ../../sw/compiler/smc.py $PROG table.vh
