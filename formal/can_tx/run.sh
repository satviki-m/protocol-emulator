#!/bin/sh
# Compile programs/can_frame_tx.sm and prove every bit it puts on the wire. Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/can_frame_tx.sm
python ../../sw/compiler/smc.py $PROG table.vh || exit 1
# progress: a whole frame must go through (the assertions alone hold for a program that does nothing)
python ../can_vector.py vector.vh || exit 1
$SBY -f can_tx.sby > can_tx.log 2>&1 & a=$!
$SBY -f can_tx_cover.sby > can_tx_cover.log 2>&1 & b=$!
wait $a; ra=$?; wait $b; rb=$?
grep -h "DONE (\|Assert failed\|Unreached" can_tx.log can_tx_cover.log | sed "s/SBY [0-9:]* //"
[ $ra = 0 ] && [ $rb = 0 ] || exit 1

# The proof must not go through for a broken program. Mutants: a header field that forgets one stuff bit, a data
# byte that is one bit short, a lost frame that is not taken back, and a frame that starts after 11 bits of any level.
mutant() {  # directory scenario sed-expression: prints one line; `mutant rejected` is the good one
  mkdir -p $1; cp can_tx_proof.v can_tx_cover.v vector.vh $1/
  for f in can_tx.sby can_tx_cover.sby; do sed 's#^\.\./\.\./#../../../#' $f > $1/$f; done
  cd $1
  sed "$3" ../$PROG > mutant.sm
  if cmp -s mutant.sm ../$PROG; then echo "mutation did not apply: $3"; return; fi
  python ../../../sw/compiler/smc.py mutant.sm table.vh > /dev/null || { echo "mutant does not compile: $3"; return; }
  if $SBY -f can_tx.sby > mutant.log 2>&1; then echo "mutant was proved: $3"; return; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $3"; return; }
  # UNKNOWN only says the induction step broke. The scripted frame runs from reset, so failing on it is a real
  # counterexample: the frame never completes (cover), or an assertion fails on the way (bmc; cover mode skips them).
  if $SBY -f can_tx_cover.sby $2 > mutant.log 2>&1; then
    sed 's/^mode cover/mode bmc/' can_tx_cover.sby > mutant_bmc.sby
    if $SBY -f mutant_bmc.sby $2 > mutant.log 2>&1; then echo "mutant passes the scripted frame: $3"; return; fi
  fi
  grep -q "Assert failed\|Unreached cover" mutant.log || { echo "mutant run on the frame did not finish: $3"; return; }
  echo "mutant rejected, with a counterexample: $3"
}
rm -rf mutant[0-9]
(mutant mutant1 ack 's/on stuff_due -> H_ST;  on c0_zero -> HL;/on c0_zero -> HL;/') > mutant1.txt &
(mutant mutant2 ack 's/send_data; c0 = 6;/send_data; c0 = 5;/') > mutant2.txt &
(mutant mutant3 lost 's/c0 = 2; rewind;/c0 = 2;/') > mutant3.txt &
(mutant mutant4 nack 's/on in_low -> BUSY/on in_low -> QUIET/') > mutant4.txt &
wait
cat mutant[1-4].txt
[ $(cat mutant[1-4].txt | grep -c "^mutant rejected") = 4 ] || exit 1
rm -rf mutant[0-9] mutant[0-9].txt
