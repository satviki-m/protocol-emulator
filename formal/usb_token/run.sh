#!/bin/sh
# Usage: ./run.sh [SBY_BIN]. Builds the table, generates reference vectors from the Python model, runs a bounded check per token.
set -e
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
python ../../sw/compiler/smc.py ../../programs/usb_ls_token_tx.sm table.vh
i=0
for tok in "IN 0x7F 0xF"; do
  i=$((i+1))
  python ../../sw/model/usb_token.py $tok vector.vh
  cat > usb_token.sby <<EOT
[options]
mode bmc
depth 304

[engines]
smtbmc z3

[script]
read_verilog -formal crc_serial.v
read_verilog -formal stuff_tracker.v
read_verilog -formal nrzi_encoder.v
read_verilog -formal tx_pipeline.v
read_verilog -formal bit_destuffer.v
read_verilog -formal nrzi_decoder.v
read_verilog -formal rx_pipeline.v
read_verilog -formal engine_slice.v
read_verilog -formal usb_token_proof.v
prep -top usb_token_proof

[files]
../../src/engine_slice.v
../../src/crc_serial.v
../../src/stuff_tracker.v
../../src/nrzi_encoder.v
../../src/tx_pipeline.v
../../src/bit_destuffer.v
../../src/nrzi_decoder.v
../../src/rx_pipeline.v
usb_token_proof.v
table.vh
vector.vh
EOT
  echo "== token $i: $tok"; $SBY -f usb_token.sby > usb_token_$i.log 2>&1 || true; grep -E "DONE|Assert failed|Reached" usb_token_$i.log | sed "s/SBY [0-9:]* //"
done
