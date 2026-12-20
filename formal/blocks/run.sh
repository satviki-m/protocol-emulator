#!/bin/sh
# Stream-block checks. Usage: ./run.sh [SBY_BIN]   Block RTL lives in ../../rtl/blocks.
set -e
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
B=../../rtl/blocks
run() {  # name top params mode depth files...
  name=$1; top=$2; params=$3; mode=$4; depth=$5; shift 5
  { echo "[options]"; echo "mode $mode"; echo "depth $depth"; echo
    echo "[engines]"; echo "smtbmc z3"; echo
    echo "[script]"
    for f in "$@"; do echo "read_verilog -formal $(basename $f)"; done
    [ -n "$params" ] && echo "chparam $params $top"; echo "prep -top $top"; echo
    echo "[files]"; for f in "$@"; do echo "$f"; done; } > "$name.sby"
  echo "== $name"; $SBY -f "$name.sby" | grep -E "DONE|Reached cover" || true
}
run stuff_can    stuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run stuff_usb    stuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 stuff_proof.v $B/stuff_tracker.v $B/bit_stuffer.v $B/bit_destuffer.v
run destuff_can  destuff_proof "-set LIMIT 5 -set ONLY_ONES 0" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run destuff_usb  destuff_proof "-set LIMIT 6 -set ONLY_ONES 1" prove 6 destuff_proof.v $B/stuff_tracker.v $B/bit_destuffer.v
run nrzi         nrzi_proof  ""                              prove 4 nrzi_proof.v $B/nrzi_encoder.v $B/nrzi_decoder.v
run crc_vectors  crc_vectors ""                              bmc 76 crc_vectors.v $B/crc_serial.v
