#!/bin/sh
# After the proofs have run: no wire in a proof's final model is used without a driver. A probe that `connect -set` failed
# to attach, or a misspelt signal, is such a wire; the solver then treats it as a free input, which can make a proof
# pass for the wrong reason (or fail for no reason). Yosys warns about these only before the scripts connect the probes,
# so the warning in the logs means nothing either way; this reads the models as they were proved.
# Usage: formal/check_undriven.sh [YOSYS_BIN]        (run the suites first)
YOSYS=${1:-yowasp-yosys}
cd "$(dirname "$0")"
models=$(find . -path '*/model/design_prep.il' -not -path '*mutant*' | sort)
[ -n "$models" ] || { echo "no proof models found: run the proofs first"; exit 1; }
bad=0; n=0
for f in $models; do
  n=$((n + 1))
  out=$($YOSYS -q -p "read_rtlil $f; check" 2>&1 | grep 'has no driver')
  if [ -n "$out" ]; then echo "UNDRIVEN in ${f%/model/design_prep.il}:"; echo "$out" | sed 's/^/  /' | head -5; bad=1; fi
done
[ $bad = 0 ] && echo "ok: no undriven wires in $n proof models"
exit $bad
