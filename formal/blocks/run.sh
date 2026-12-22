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
run stuff_can    stuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run stuff_usb    stuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run destuff_can  destuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run destuff_usb  destuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run nrzi         nrzi_proof  ""                              prove 4 nrzi_proof.v $B/nrzi_encoder.v $B/nrzi_decoder.v
PIPES="$B/crc_serial.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v $B/nrzi_encoder.v $B/nrzi_decoder.v $B/tx_pipeline.v $B/rx_pipeline.v"
run frame_usb5  frame_proof "-set M 11 -set CW 5 -set POLY 5 -set INIT 31 -set RESIDUE 12 -set INVERT 1 -set LIMIT 6 -set ONLY_ONES 1 -set NRZI 1" bmc 26 frame_proof.v $PIPES
run frame_can   frame_proof "-set M 12 -set CW 15 -set POLY 17817 -set INIT 0 -set RESIDUE 0 -set INVERT 0 -set LIMIT 5 -set ONLY_ONES 0 -set NRZI 0" bmc 36 frame_proof.v $PIPES
run crc_vectors  crc_vectors ""                              bmc 76 crc_vectors.v $B/crc_serial.v
