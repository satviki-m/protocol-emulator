#!/bin/sh
# E9 proof-feasibility sweep: prove engine_opt == engine_ref for ANY table, for several table sizes.
# Usage: ./run_e9.sh [SBY_BIN] [ABITS...]   (default sby: yowasp-sby)
SBY=${1:-yowasp-sby}; shift
for A in ${@:-2 3 4}; do
  sed "s/@ABITS@/$A/" e9.sby.in > e9_a$A.sby
  start=$(date +%s)
  $SBY -f e9_a$A.sby > e9_a$A.log 2>&1
  rc=$?
  end=$(date +%s)
  echo "ABITS=$A states=$((1<<A)) rc=$rc time=$((end-start))s : $(grep -E 'DONE \(|Status:' e9_a$A.log | tail -1)"
done
