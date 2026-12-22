#!/bin/sh
# Prove that taking the detector's bit-time counter off the unit computed in the same clock changes nothing, and that
# the input filter gives what that proof assumes. Usage: ./run.sh [SBY_BIN]
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f detect_timing.sby        # the equivalence, and covers: a strobe and a counted unit are reachable
$sby -f filter.sby               # the inputs of detect_measure hold each level for 4 clocks
# broken copies must fail: the counter without the first learned unit; a filter that lets 3 clocks through
mkdir -p mutant
mutant() {                       # job file sed-expression
  sed "$3" ../../src/$2 > mutant/$2
  cmp -s ../../src/$2 mutant/$2 && { echo "mutant did not apply: $3"; exit 1; }
  sed "s#\.\./\.\./src/$2#mutant/$2#" $1.sby > mutant_$1.sby
  if [ $1 = detect_timing ]; then task=prove; else task=; fi
  if $sby -f mutant_$1.sby $task > mutant/$1.log 2>&1; then echo "mutant was proved: $3"; exit 1; fi
  grep -q 'Assert failed' mutant/$1.log || { echo "mutant broke the run, not the proof: $3"; cat mutant/$1.log; exit 1; }
  echo "mutant rejected: $2 $3"
}
mutant detect_timing detect_measure.v 's/ || (learn \&\& wa < unit_r) || restart;/;/'
mutant filter autodetect.v "s/held_a == 2'd3/held_a == 2'd2/"
