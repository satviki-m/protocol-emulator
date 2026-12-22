#!/bin/sh
# Prove that the protocol detector cannot drive its bus without every safeguard, for any inputs; and that removing a
# safeguard is noticed. Usage: ./run.sh [SBY_BIN]
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f tx_gate.sby
$sby -f tx_gate_cover.sby   # non-vacuity: both pads can be pulled
mkdir -p mutant
sed 's#\.\./\.\./src/tx_gate.v#mutant/tx_gate.v#' tx_gate.sby > mutant.sby
for m in "s/if (!enable_sync\[1\]) seen_low <= 1'b1;/seen_low <= 1'b1;/" 's/\& tx_pads \& /\& /' \
         's/auto_on ? 2.b00 : eng_out/eng_out/' 's/enable_sync\[1\] && enable_pin;/enable_sync[1];/' \
         "s/else if (ready) open <= 1'b1;/else open <= 1'b1;/" 's/ && confirmed && / \&\& /'; do
  sed "$m" ../../src/tx_gate.v > mutant/tx_gate.v
  cmp -s ../../src/tx_gate.v mutant/tx_gate.v && { echo "mutant did not apply: $m"; exit 1; }
  if $sby -f mutant.sby > /dev/null 2>&1; then echo "mutant was proved: $m"; exit 1; fi
  echo "mutant rejected: $m"
done
