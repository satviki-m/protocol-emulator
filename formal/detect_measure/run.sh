#!/bin/sh
# Prove what the detector's measurement never does (detect_measure_proof.v), for anything on the wires; check that on a
# clean signal it finds the right bit time (bounded); and that broken copies give counterexamples.
# Usage: ./run.sh [SBY_BIN]        (the clean-signal check takes a few minutes)
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f prove.sby                 # safety, by induction
$sby -f clean.sby                 # any bit time of 4 to 7 clocks, any data, 60 clocks
sed 's/^mode bmc/mode cover/' clean.sby > clean_cover.sby
$sby -f clean_cover.sby           # non-vacuity: a single bit is measured
mkdir -p broken
mutant() {                        # job sed-expression
  sed "$2" ../../src/detect_measure.v > broken/detect_measure.v
  if cmp -s ../../src/detect_measure.v broken/detect_measure.v; then echo "mutant did not apply: $2"; exit 1; fi
  sed 's#\.\./\.\./src/detect_measure\.v#broken/detect_measure.v#; s/^mode prove/mode bmc/; s/^depth .*/depth 30/' $1.sby > mutant.sby
  if $sby -f mutant.sby > mutant.log 2>&1; then echo "mutant passes: $2"; exit 1; fi
  grep -q "Assert failed" mutant.log || { echo "mutant run did not finish: $2"; exit 1; }
  echo "mutant rejected, with a counterexample: $2"
}
mutant prove "s/sub_next == {1'b0, unit_r\[19:1\]}/sub_next == unit_r/"
mutant prove "s/assign confirmed = kind != 2'd0 \&\& count == 5'd31;/assign confirmed = kind != 2'd0 \&\& count == 5'd0;/"
mutant prove "s/DECIDE_EDGES = 8'd255/DECIDE_EDGES = 8'd4/"
mutant prove "s/(best >= FRAMES_NEEDED)/(best >= 4'd0)/"
mutant clean "s/(learn \&\& wa < unit_r) ? wa/learn ? wa/"
mutant clean "s/chg\[p\] ? 20'd1 :/chg[p] ? 20'd2 :/"
rm -rf broken mutant mutant.sby mutant.log
