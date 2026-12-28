#!/bin/sh
# Prove engine_slice equals the golden model in engine_proof.v for any program table. Usage: ./run.sh [SBY_BIN] [ABITS...]
# Default table sizes: ABITS 2 and 5 (4 states, and the 32 states the chip has).
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
[ $# -gt 0 ] && shift

job() {  # name mode depth abits engine_slice.v extra_read_flags [flags_for_engine_slice]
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
read_verilog -formal $7 engine_slice.v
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
  's/cv\[cond0\] ? a0\[ABITS-1:0\] :/cv[cond1] ? a1[ABITS-1:0] :/' \
  's/{a2\[ABITS\],     a0/{1'"'"'b0,          a0/' \
  's/{a2\[ABITS + 1\], a1/{a2[ABITS],     a1/' \
  's/stuff_error_seen, rx_crc_ok}/rx_crc_ok, stuff_error_seen}/' \
  's/drive\[0\] <= (nw_pline != 2.d3);/drive[0] <= 1'"'"'b1;/' \
  's/w0\[3\*AW+4 +: 2\] != 2.d3, w0\[3\*AW+2/w0[3*AW+4 +: 2] != 2'"'"'d2, w0[3*AW+2/' \
  's/(((rx ^ match_byte) \& match_mask) == 8'"'"'d0)/((rx \& match_mask) == match_byte)/' \
  's/dwell_cnt <= cur_half;/dwell_cnt <= cur_dwell;/' \
  's/if (!(is_recv_op \&\& !rx_valid)) c0/c0/' \
  "s/4'd10, 4'd11: line <= pipe_level;/4'd10: line <= pipe_level;/" \
  's/\.restart(pull_now)/.restart(1'"'"'b0)/' ; do
  n=$((n+1))
  sed "$edit" ../../src/engine_slice.v > mutant/engine_slice.v
  if cmp -s mutant/engine_slice.v ../../src/engine_slice.v; then echo "mutation did not apply: $edit"; exit 1; fi
  if job mutant_$n prove 4 2 mutant/engine_slice.v > /dev/null; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant_$n.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected: $edit"
done

# The pulse timer: every path has a mutant, and each must give a counterexample from reset (bounded check), not only
# break the induction step. Not here: the count stopping at 255, which a run from reset needs 255 ticks to show.
while IFS= read -r edit; do
  n=$((n+1))
  sed "$edit" ../../src/engine_slice.v > mutant/engine_slice.v
  if cmp -s mutant/engine_slice.v ../../src/engine_slice.v; then echo "mutation did not apply: $edit"; exit 1; fi
  if job mutant_$n bmc 8 2 mutant/engine_slice.v "" -DNO_PULSE_CHECK > /dev/null; then echo "mutant passes: $edit"; exit 1; fi
  grep -q "Assert failed" mutant_$n.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected, with a counterexample: $edit"
done <<'MUTANTS'
s/edge_now || (edge_seen \&\& !evaluate)/edge_seen \&\& !evaluate/
s/width      <= timer_next;/width      <= timer;/
s/long_pulse <= (width >= pulse_long);/long_pulse <= (width > pulse_long);/
s/long_pulse <= (timer_next >= pulse_long);/long_pulse <= (timer_next > pulse_long);/
s/timed_out  <= (timer_next >= pulse_timeout);/timed_out  <= (timer_next > pulse_timeout);/
s/timed_out  <= (timer_next >= pulse_timeout);/timed_out  <= (timer >= pulse_timeout);/
s/timed_out  <= (pulse_timeout == 8'd0);              /timed_out  <= 1'b0;/
s/long_pulse <= (pulse_long == 8'd0);  /long_pulse <= 1'b0;/
s/^        timed_out  <= (pulse_timeout == 8'd0);/        timed_out  <= timed_out;/
s/{timed_out, long_pulse, edge_seen,/{long_pulse, timed_out, edge_seen,/
s/pulse_rx ? long_pulse : miso;/miso;/
s/4'd4: rx <= {rx\[6:0\], rx_level};/4'd4: rx <= {rx[6:0], miso};/
s/\.level(rx_level)/.level(miso)/
s/(nw_blk == 4'd7)  ? width /(nw_blk == 4'd7)  ? timer /
s/|| nw_blk == 4'd7 ||/||/
s/^        timer      <= 8'd0;/        timer      <= timer_next;/
s/^      edge_seen  <= 1'b0;//
s/^      timer      <= 8'd0;//
s/^      width      <= 8'd0;//
MUTANTS
# the count stops at 255: from an arbitrary state the induction step must break
n=$((n+1))
sed "s/(tick \&\& timer != 8'hFF) ? timer + 8'd1 : timer;/tick ? timer + 8'd1 : timer;/" ../../src/engine_slice.v > mutant/engine_slice.v
if cmp -s mutant/engine_slice.v ../../src/engine_slice.v; then echo "mutation did not apply: saturation"; exit 1; fi
if job mutant_$n prove 4 2 mutant/engine_slice.v > /dev/null; then echo "mutant was proved: saturation"; exit 1; fi
grep -q "Assert failed" mutant_$n.log || { echo "mutant run did not finish: saturation"; exit 1; }
echo "mutant rejected (induction only): the timer wraps past 255"
rm -rf mutant mutant_*
