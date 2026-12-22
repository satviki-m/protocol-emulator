#!/bin/sh
# Prove the WS2812 and SK6812 programs against one monitor (phase of 24 and of 18 ticks).
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/ws2812_tx.sm

job() {  # name mode depth
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    for f in $RTL; do echo "read_verilog -formal $f"; done
    echo "read_verilog -formal ws2812_proof.v"
    echo "prep -flatten -top ws2812_proof"
    printf '\n[files]\n'
    for f in $RTL; do echo "../../src/$f"; done
    printf 'ws2812_proof.v\ntable.vh\nphase.vh\n'; } > $1.sby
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

for job_of in ws2812_tx:24 sk6812_tx:18; do
  PROG=../../programs/${job_of%:*}.sm
  printf '`define PHASE 7\047d%s\n' ${job_of#*:} > phase.vh
  compile $PROG
  job prove prove 4; rc=$?; show prove; [ $rc = 0 ] || exit 1
  # non-vacuity: a whole byte and the start of the next one are reachable
  job cover cover 600; sed -i 's/^read_verilog -formal ws2812_proof.v/read_verilog -formal -DCOVER ws2812_proof.v/' cover.sby
  $SBY -f cover.sby > cover.log 2>&1; rc=$?; show cover; [ $rc = 0 ] || exit 1
done

# Mutants: seven bits, a phase one tick long, the bits LSB first.
mutant 's/c0 = 8/c0 = 7/'
mutant '/state HIGH/s/dwell 23/dwell 24/;/state HIGH/s/dwell 17/dwell 18/'
mutant 's/shift_out_msb/shift_out/'
rm -f mutant.sm mutant.sby; rm -rf mutant
