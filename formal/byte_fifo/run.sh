#!/bin/sh
# The byte FIFO: flags and level for any history (unbounded), and a mutant. With `deep` also the order of the data
# up to 20 cycles (passes; about half an hour with z3).
# Usage: ./run.sh [SBY_BIN] [deep]
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f flags.sby
if [ "$2" = deep ]; then $sby -f data.sby; fi
$sby -f cover.sby   # non-vacuity: full with the pointers wrapped
# the bug this was written for: `full` computed from the subtraction itself, widened to 32 bits
mkdir -p mutant
sed 's/assign full  = level == DEPTH;/assign full  = (wr - rd) == DEPTH;/' ../../src/byte_fifo.v > mutant/byte_fifo.v
cmp -s ../../src/byte_fifo.v mutant/byte_fifo.v && { echo "mutant did not apply"; exit 1; }
sed 's#\.\./\.\./src/byte_fifo.v#mutant/byte_fifo.v#' flags.sby > mutant.sby
if $sby -f mutant.sby > /dev/null 2>&1; then echo "mutant was proved: the proof is vacuous"; exit 1; fi
echo "mutant rejected: full from (wr - rd)"
