#!/bin/sh
# Compile capture.sm and check it on the real engine with yosys' built-in SAT solver: all input waveforms for 44 clocks
# (two pushed bytes). Also: a push really happens, and a mutant program (uneven spacing) is rejected.
cd "$(dirname "$0")/../.."
S=src
RTL="$S/engine_slice.v $S/tx_pipeline.v $S/crc_serial.v $S/stuff_tracker.v $S/nrzi_encoder.v $S/rx_pipeline.v $S/bit_destuffer.v $S/nrzi_decoder.v"
check() { # program outdir sat-options
  mkdir -p $2 && python sw/compiler/smc.py $1 $2/capture_table.vh > /dev/null && cp explore/capture/capture_proof.v $2/ || exit 1
  r=""; for f in $RTL; do r="$r read_verilog -formal $f;"; done
  ${YOSYS:-yowasp-yosys} -p "$r read_verilog -formal -I$2 $2/capture_proof.v; prep -flatten -top capture_proof; async2sync;
    chformal -assume -early; sat -seq 44 -set-init-zero $3 -show miso -show rx_push capture_proof" > $2/sat.log 2>&1
  grep -E "SUCCESS!|FAIL!|^ERROR" $2/sat.log | head -1
}
echo "asserts, all waveforms:";  check explore/capture/capture.sm explore/out/capture "-prove-asserts"
echo "can rx_push stay 0? (FAIL expected):"; check explore/capture/capture.sm explore/out/capture_push "-prove rx_push 0"
sed 's/state S8   { dwell 0;/state S8   { dwell 1;/' explore/capture/capture.sm > explore/out/capture_mutant.sm
echo "mutant S8 dwell 1 (FAIL expected):"; check explore/out/capture_mutant.sm explore/out/capture_mutant "-prove-asserts"
