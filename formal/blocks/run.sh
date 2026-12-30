#!/bin/sh
# Stream-block checks. Usage: ./run.sh [SBY_BIN]   Block RTL lives in ../../src.
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
B=../../src
run() {  # name top params mode depth files...
  name=$1; top=$2; params=$3; mode=$4; depth=$5; shift 5
  { echo "[options]"; echo "mode $mode"; echo "depth $depth"; echo
    echo "[engines]"; echo "smtbmc z3"; echo
    echo "[script]"
    for f in "$@"; do echo "read_verilog -formal $(basename $f)"; done
    [ -n "$params" ] && echo "chparam $params $top"; echo "prep -top $top"; echo
    echo "[files]"; for f in "$@"; do echo "$f"; done; } > "$name.sby"
  echo "== $name"; $SBY -f "$name.sby" > "$name.log" 2>&1; rc=$?
  grep -E "DONE|Reached cover|Assert failed" "$name.log"
  [ $rc = 0 ] || { echo "FAILED: $name"; exit 1; }
}
echo "== tick"; $SBY -f tick.sby > tick.log 2>&1 || { cat tick.log; echo "FAILED: tick"; exit 1; }
run stuff_can    stuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run stuff_usb    stuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run destuff_can  destuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run destuff_usb  destuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run nrzi         nrzi_proof  ""                              prove 4 nrzi_proof.v $B/nrzi_encoder.v $B/nrzi_decoder.v
PIPES="$B/crc_serial.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v $B/nrzi_encoder.v $B/nrzi_decoder.v $B/tx_pipeline.v $B/rx_pipeline.v"
run frame_usb5  frame_proof "-set M 11 -set CW 5 -set POLY 5 -set INIT 31 -set RESIDUE 12 -set INVERT 1 -set LIMIT 6 -set ONLY_ONES 1 -set NRZI 1" bmc 26 frame_proof.v $PIPES
run frame_can   frame_proof "-set M 12 -set CW 15 -set POLY 17817 -set INIT 0 -set RESIDUE 0 -set INVERT 0 -set LIMIT 5 -set ONLY_ONES 0 -set NRZI 0" bmc 40 frame_proof.v $PIPES
run crc_vectors  crc_vectors ""                              bmc 76 crc_vectors.v $B/crc_serial.v

# `cover` statements are not run by the bmc jobs above, so run them: the ends of the frames and of the message must be
# reachable.
USB5="-set M 11 -set CW 5 -set POLY 5 -set INIT 31 -set RESIDUE 12 -set INVERT 1 -set LIMIT 6 -set ONLY_ONES 1 -set NRZI 1"
run frame_usb5_cover  frame_proof "$USB5" cover 26 frame_proof.v $PIPES
run frame_can_cover   frame_proof "-set M 12 -set CW 15 -set POLY 17817 -set INIT 0 -set RESIDUE 0 -set INVERT 0 -set LIMIT 5 -set ONLY_ONES 0 -set NRZI 0" cover 40 frame_proof.v $PIPES
run crc_vectors_cover crc_vectors ""                              cover 76 crc_vectors.v $B/crc_serial.v

# Mutants: a message one bit short, and a transmitter that never sends. Both used to pass.
dead() {  # name of a job above, harness file, sed expression
  mkdir -p mutant; sed "$3" $2 > mutant/$2
  if cmp -s mutant/$2 $2; then echo "mutation did not apply: $3"; exit 1; fi
  sed "s#^$2\$#mutant/$2#" $1.sby > mutant_$1.sby
  if $SBY -f mutant_$1.sby > mutant_$1.log 2>&1; then echo "mutant passed: $1 $3"; exit 1; fi
  grep -q "DONE (FAIL" mutant_$1.log || { echo "mutant run did not finish: $1 $3"; exit 1; }
  echo "mutant rejected: $1 $3"
}
dead crc_vectors       crc_vectors.v "s/n < 7'd72/n < 7'd71/"
dead crc_vectors_cover crc_vectors.v "s/n < 7'd72/n < 7'd71/"
dead frame_usb5        frame_proof.v 's/wire sending = .*;/wire sending = 1'"'"'b0;/'
dead frame_usb5_cover  frame_proof.v 's/wire sending = .*;/wire sending = 1'"'"'b0;/'
dead frame_can         frame_proof.v 's/wire sending = .*;/wire sending = 1'"'"'b0;/'
dead frame_can_cover   frame_proof.v 's/wire sending = .*;/wire sending = 1'"'"'b0;/'
rm -rf mutant mutant_*
