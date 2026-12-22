#!/bin/sh
# Compile programs/servo_tx.sm and prove the pulse width for every value. (No cover trace: a frame is thousands of
# ticks long. The mutants show that the assertions are reached.)
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/servo_tx.sm

job() {  # name mode depth
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    for f in $RTL; do echo "read_verilog -formal $f"; done
    echo "read_verilog -formal servo_proof.v"
    echo "prep -flatten -top servo_proof"
    printf '\n[files]\n'
    for f in $RTL; do echo "../../src/$f"; done
    printf 'servo_proof.v\ntable.vh\n'; } > $1.sby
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

# Mutants: a coarse step one tick short, three shifts instead of four, a shorter base millisecond.
mutant '/state C2 /s/dwell 30/dwell 29/'
mutant '/state S4/s/shift_out;//'
mutant '/state BASEW/s/dwell 31/dwell 30/'
rm -f mutant.sm mutant.sby; rm -rf mutant
