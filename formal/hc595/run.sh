#!/bin/sh
# Compile programs/hc595_tx.sm and prove the clock, data and latch behaviour.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/hc595_tx.sm

job() {  # name mode depth
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    for f in $RTL; do echo "read_verilog -formal $f"; done
    echo "read_verilog -formal hc595_proof.v"
    echo "prep -flatten -top hc595_proof"
    printf '\n[files]\n'
    for f in $RTL; do echo "../../src/$f"; done
    printf 'hc595_proof.v\ntable.vh\n'; } > $1.sby
  $SBY -f $1.sby > $1.log 2>&1
}
RTL="crc_serial.v stuff_tracker.v nrzi_encoder.v tx_pipeline.v bit_destuffer.v nrzi_decoder.v rx_pipeline.v engine_slice.v"
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }
mutant() {  # sed expression: the proof must fail for the broken program
  sed "$1" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $1"; exit 1; fi
  compile mutant.sm
  if job mutant prove 4; then echo "mutant was proved: $1"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $1"; exit 1; }
  echo "mutant rejected: $1"
}

compile $PROG
job prove prove 4; rc=$?; show prove; [ $rc = 0 ] || exit 1
job cover cover 120; sed -i 's/^read_verilog -formal hc595_proof.v/read_verilog -formal -DCOVER hc595_proof.v/' cover.sby
$SBY -f cover.sby > cover.log 2>&1; rc=$?; show cover; [ $rc = 0 ] || exit 1   # non-vacuity

# Mutants: LSB first, seven bits after the first byte, the latch one byte early, the data changed with the clock high.
mutant 's/shift_out_msb/shift_out/'
mutant '/state PULL/s/c0 = 8/c0 = 7/'
mutant 's/on c1_zero -> LATCH;  else -> NEXT/on c1_zero -> NEXT;  else -> LATCH/'
mutant '/state CLK/s/pins sck=1;/pins sck=1; shift_out_msb;/'
rm -f mutant.sm mutant.sby; rm -rf mutant
