#!/bin/sh
# Sequential equivalence (yosys equiv_induct) of the behaviour-preserving engine variants against src/engine_slice.v.
cd "$(dirname "$0")/.."
python explore/variants/make_engine.py || exit 1
DEPS="src/tx_pipeline.v src/crc_serial.v src/stuff_tracker.v src/nrzi_encoder.v src/rx_pipeline.v src/bit_destuffer.v src/nrzi_decoder.v"
for v in ${@:-onehot lateselect}; do
  R=""; for f in $DEPS; do R="$R read_verilog -sv $f;"; done
  script="$R read_verilog -sv src/engine_slice.v; chparam -set ABITS 5 engine_slice; prep -flatten -top engine_slice; design -stash gold;
    $R read_verilog -sv explore/out/engine_$v.v; chparam -set ABITS 5 engine_slice; prep -flatten -top engine_slice; design -stash gate;
    design -copy-from gold -as gold engine_slice; design -copy-from gate -as gate engine_slice;
    equiv_make gold gate equiv; hierarchy -top equiv; equiv_simple -undef; equiv_induct -undef; equiv_status -assert"
  if ${YOSYS:-yowasp-yosys} -q -p "$script" > explore/out/equiv_$v.log 2>&1; then echo "$v: equivalent"; else echo "$v: NOT PROVED (explore/out/equiv_$v.log)"; fi
done
