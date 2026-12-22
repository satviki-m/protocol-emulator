#!/bin/sh
# Safety of the protocol detector's controller (autodetect_proof.v), for anything the measurement reports, and that two
# broken safeguards give a counterexample. Usage: ./run.sh [SBY_BIN]
# Not checked: that the states after a program load are reachable. A load takes hundreds of clocks, so
# `yowasp-sby -f autodetect_cover.sby` runs for hours; the safeguards those states protect have no planted fault here.
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f autodetect.sby
mkdir -p broken
sed 's#\.\./\.\./src/autodetect\.v#broken/autodetect.v#; s/^mode prove/mode bmc/; s/^depth .*/depth 40/' autodetect.sby > mutant.sby
while IFS= read -r m; do
  sed "$m" ../../src/autodetect.v > broken/autodetect.v
  if cmp -s ../../src/autodetect.v broken/autodetect.v; then echo "mutant did not apply: $m"; exit 1; fi
  if $sby -f mutant.sby > mutant.log 2>&1; then echo "mutant passes: $m"; exit 1; fi
  grep -q "Assert failed" mutant.log || { echo "mutant run did not finish: $m"; exit 1; }
  echo "mutant rejected, with a counterexample: $m"
done <<'MUTANTS'
s/state <= S_OFF;$/state <= S_CLEAR;/
s/state <= sync_s\[1\] ? S_CLEAR : S_OFF;/state <= S_CLEAR;/
MUTANTS
rm -rf broken mutant mutant.sby mutant.log
