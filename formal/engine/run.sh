#!/bin/sh
# Prove engine_slice equals the golden model in engine_proof.v for any program table. Usage: ./run.sh [SBY_BIN] [ABITS...]
# Default table sizes: ABITS 2 and 5 (4 states, and the 32 states the chip has).
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
[ $# -gt 0 ] && shift

job() {  # name mode depth abits engine_slice.v extra_read_flags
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
read_verilog -formal $6 engine_proof.v
chparam -set ABITS $4 engine_proof
hierarchy -top engine_proof
proc
flatten
cd engine_proof
connect -set probe_tx_prev dut.pipe.nrzi.previous
connect -set probe_seen dut.edge_seen
connect -set probe_timer dut.timer
connect -set probe_width dut.width
cd ..
prep -top engine_proof

[files]
$5
../../src/crc_serial.v
../../src/stuff_tracker.v
../../src/nrzi_encoder.v
../../src/tx_pipeline.v
../../src/bit_destuffer.v
../../src/nrzi_decoder.v
../../src/rx_pipeline.v
engine_proof.v
EOT
  $SBY -f $1.sby > $1.log 2>&1
  rc=$?
  grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"
  return $rc
}

for a in ${@:-2 5}; do
  job prove_a$a prove 4 $a ../../src/engine_slice.v || exit 1
done
job cover cover 24 4 ../../src/engine_slice.v -DCOVER || exit 1    # non-vacuity

# The proof must fail for a broken engine (otherwise it proves nothing). Each mutant changes one line of engine_slice.
mkdir -p mutant
n=0
for edit in \
  's/cv\[a0\[ABITS +: 4\]\] ? a0\[ABITS-1:0\] :/cv[a1[ABITS +: 4]] ? a1[ABITS-1:0] :/' \
  's/dwell_cnt <= cur_half;/dwell_cnt <= cur_dwell;/' \
  's/if (!(is_recv_op \&\& !rx_valid)) c0/c0/' \
  "s/4'd10, 4'd11: line <= pipe_level;/4'd10: line <= pipe_level;/" \
  's/\.restart(pull_now)/.restart(1'"'"'b0)/' \
  's/edge_now || (edge_seen \&\& !evaluate)/edge_seen \&\& !evaluate/' \
  's/width <= timer_next;/width <= timer;/' ; do
  n=$((n+1))
  sed "$edit" ../../src/engine_slice.v > mutant/engine_slice.v
  if cmp -s mutant/engine_slice.v ../../src/engine_slice.v; then echo "mutation did not apply: $edit"; exit 1; fi
  if job mutant_$n prove 4 2 mutant/engine_slice.v > /dev/null; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant_$n.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected: $edit"
done
rm -rf mutant mutant_*
