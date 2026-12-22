#!/bin/sh
# Usage: ./run.sh [SBY_BIN]. Builds the table, generates reference vectors from the Python model, runs a bounded check
# per token. Fails if any token's wire levels differ, or if a broken program passes.
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/usb_ls_token_tx.sm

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
prep -flatten -top usb_token_proof
opt -full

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

check() {  # log PID ADDR ENDP
  log=$1; shift
  python ../../sw/model/usb_token.py "$@" vector.vh || exit 1
  $SBY -f usb_token.sby > $log 2>&1
}

python ../../sw/compiler/smc.py $PROG table.vh || exit 1
# Stuff bits (at most two per token) can only fall among the address/endpoint bits or the CRC:
#   OUT 0x17 0xC: address/endpoint and middle of the CRC      IN 0x3F 0xA: after the last CRC bit
#   SOF 0x5F 0xF: after the first CRC bit                     SETUP 0x60 0xF: after the last address/endpoint bit
#   OUT 0x15 0x1: none                                        IN 0x7F 0xF: the token the cocotb tests use
i=0
for tok in "OUT 0x17 0xC" "IN 0x3F 0xA" "SOF 0x5F 0xF" "SETUP 0x60 0xF" "OUT 0x15 0x1" "IN 0x7F 0xF"; do
  i=$((i+1))
  check usb_token_$i.log $tok; rc=$?
  grep -E "DONE|Assert failed" usb_token_$i.log | sed "s/SBY [0-9:]* //"
  [ $rc = 0 ] || { echo "token failed: $tok"; exit 1; }
done

# The check must fail for a broken program: the CRC phase forgets that a stuff bit can be due.
sed '/state CRC /,/else -> CRC }/s/on stuff_due -> CRC_S;  //' $PROG > mutant.sm
if cmp -s mutant.sm $PROG; then echo "mutation did not apply"; exit 1; fi
python ../../sw/compiler/smc.py mutant.sm table.vh
# with no arc left to CRC_S from the loop, a stuff bit that falls inside the CRC loop is never sent
if check mutant.log OUT 0x17 0xC; then echo "mutant passed"; exit 1; fi
grep -q "DONE (FAIL" mutant.log || { echo "mutant run did not finish"; exit 1; }
echo "mutant rejected"
rm -f mutant.sm mutant.log
python ../../sw/compiler/smc.py $PROG table.vh
