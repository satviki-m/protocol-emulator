#!/bin/sh
# Prove table_mem_latch against a flip-flop reference (induction), check it is not vacuous, and that a mutant fails.
# Run from anywhere; needs yowasp-sby (or pass an sby binary).
cd "$(dirname "$0")"
SBY="${1:-yowasp-sby} --yosys yowasp-yosys --smtbmc yowasp-yosys-smtbmc"
mkdir -p ../out
job() { # name mode depth file read_flags
  printf '[options]\nmode %s\ndepth %s\n[engines]\nsmtbmc z3\n[script]\nread_verilog -formal %s\nread_verilog -formal %s table_latch_proof.v\nprep -top table_latch_proof\n[files]\n%s\ntable_latch_proof.v\n' "$2" "$3" "$(basename $4)" "$5" "$4" > ../out/$1.sby
  cp -u $4 table_latch_proof.v ../out/ 2>/dev/null
  (cd ../out && $SBY -f $1.sby > $1.log 2>&1); rc=$?
  grep -E "DONE \(" ../out/$1.log | sed "s/SBY [0-9:]* //"
  return $rc
}
job tl_prove prove 8 table_mem_latch.v "" || exit 1
job tl_cover cover 24 table_mem_latch.v -DCOVER || exit 1
sed 's/gate\[k\] <= we && (waddr == k\[AB-1:0\]);/gate[k] <= we;/' table_mem_latch.v > ../out/table_mem_mutant.v
if job tl_mutant bmc 8 ../out/table_mem_mutant.v ""; then echo "mutant passed: proof is vacuous"; exit 1; fi
echo "mutant rejected"
