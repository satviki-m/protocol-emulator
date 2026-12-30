#!/bin/sh
# Safety of the protocol detector's controller (autodetect_proof.v), for anything the measurement reports, and that
# broken safeguards are noticed. Usage: ./run.sh [SBY_BIN]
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
# these go wrong only after a program load: the induction step, which passes for the real one, has to fail
sed 's#\.\./\.\./src/autodetect\.v#broken/autodetect.v#' autodetect.sby > mutant.sby
while IFS= read -r m; do
  sed "$m" ../../src/autodetect.v > broken/autodetect.v
  if cmp -s ../../src/autodetect.v broken/autodetect.v; then echo "mutant did not apply: $m"; exit 1; fi
  if $sby -f mutant.sby > mutant.log 2>&1; then echo "mutant passes: $m"; exit 1; fi
  grep -q "Assert failed" mutant.log || { echo "mutant run did not finish: $m"; exit 1; }
  echo "mutant rejected: $m"
done <<'MUTANTS'
s/loaded \&\& matched \&\& good_enough/loaded \&\& matched/
s/loaded \&\& matched \&\& good_enough/loaded \&\& good_enough/
s/failed \&\& bridging \&\& !host_takes_over/failed/
s/ \&\& prog == P_UART_RX;    /;    /
s/clocked_prog ? clock_half >= 20'd8/clocked_prog ? 1'b1/
s/parity_frame ? 4'd3 : 4'd2/4'd2/
MUTANTS
rm -rf broken mutant mutant.sby mutant.log
