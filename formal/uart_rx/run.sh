#!/bin/sh
# Compile programs/uart_rx.sm and prove what it delivers for any waveform. Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/uart_rx.sm

job() {  # name mode depth top extra_file
  cat > $1.sby <<EOT
[options]
mode $2
depth $3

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
read_verilog -formal uart_rx_proof.v
${5:+read_verilog -formal $5}
prep -flatten -top $4

[files]
../../src/crc_serial.v
../../src/stuff_tracker.v
../../src/nrzi_encoder.v
../../src/tx_pipeline.v
../../src/bit_destuffer.v
../../src/nrzi_decoder.v
../../src/rx_pipeline.v
../../src/engine_slice.v
uart_rx_proof.v
table.vh
$5
EOT
  $SBY -f $1.sby > $1.log 2>&1
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }

compile $PROG
job prove prove 4 uart_rx_proof; rc=$?; show prove; [ $rc = 0 ] || exit 1
job cover cover 405 uart_rx_cover uart_rx_cover.v; rc=$?; show cover; [ $rc = 0 ] || exit 1   # non-vacuity
# the same harness bounded: SymbiYosys does not check assertions in cover mode, and the harness has some
job bounded bmc 405 uart_rx_cover uart_rx_cover.v; rc=$?; show bounded; [ $rc = 0 ] || exit 1

# The proof must fail for a broken program. Mutants: seven data bits, a sample point one tick late, no glitch check,
# and a byte delivered whatever the stop bit is.
for edit in 's/c0 = 8;/c0 = 7;/' '/state START/s/dwell 2/dwell 3/' 's/on in_low -> WAIT;  else -> IDLE/else -> WAIT/' \
            's/on in_high -> PUSH;  else -> ERR/on in_high -> PUSH;  else -> PUSH/'; do
  sed "$edit" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $edit"; exit 1; fi
  # the last mutant leaves ERR unreachable, which smc.py rejects: drop that state too (no sed -i: it differs on macOS)
  case "$edit" in *"else -> PUSH/") sed '/state ERR/,$d' mutant.sm > mutant.cut && mv mutant.cut mutant.sm ;; esac
  compile mutant.sm
  if job mutant prove 4 uart_rx_proof; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $edit"; exit 1; }
  # UNKNOWN only says the induction step broke. The scripted traffic runs from reset, so failing on it is a real
  # counterexample: the cover is never reached, or an assertion fails on the way (bmc; cover mode skips assertions).
  if job mutant cover 405 uart_rx_cover uart_rx_cover.v; then
    if job mutant bmc 405 uart_rx_cover uart_rx_cover.v; then echo "mutant passes the scripted traffic: $edit"; exit 1; fi
  fi
  grep -q "Assert failed\|Unreached cover" mutant.log || { echo "mutant run on the traffic did not finish: $edit"; exit 1; }
  echo "mutant rejected, with a counterexample: $edit"
done
rm -f mutant.sm mutant.sby; rm -rf mutant
