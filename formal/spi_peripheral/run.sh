#!/bin/sh
# Compile programs/spi_peripheral_mode0.sm and prove both directions against a mode 0 controller. Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/spi_peripheral_mode0.sm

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
read_verilog -formal spi_peripheral_proof.v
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
spi_peripheral_proof.v
table.vh
$5
EOT
  $SBY -f $1.sby > $1.log 2>&1
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }

compile $PROG
job prove prove 4 spi_peripheral_proof; rc=$?; show prove; [ $rc = 0 ] || exit 1
job cover cover 170 spi_peripheral_cover spi_peripheral_cover.v; rc=$?; show cover; [ $rc = 0 ] || exit 1   # non-vacuity
# the same harness bounded: SymbiYosys does not check assertions in cover mode, and the harness has some
job bounded bmc 170 spi_peripheral_cover spi_peripheral_cover.v; rc=$?; show bounded; [ $rc = 0 ] || exit 1

# The proof must fail for a broken program. Mutants: the reply goes out LSB first, seven bits are counted on the path
# without a reply, the byte is not handed to the host, and the first MISO bit is not put out before the first edge.
for edit in '/state NEXT /s/shift_out_msb/shift_out/' '/state EMPTY/s/c0 = 8/c0 = 7/' '/state DONE /s/push;//' \
            '/state FIRST/s/shift_out_msb;//'; do
  sed "$edit" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $edit"; exit 1; fi
  compile mutant.sm
  if job mutant prove 4 spi_peripheral_proof; then echo "mutant was proved: $edit"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $edit"; exit 1; }
  echo "mutant rejected: $edit"
  # UNKNOWN only says the induction step broke. The scripted traffic runs from reset, so failing on it is a real
  # counterexample: the cover is never reached, or an assertion fails on the way (bmc; cover mode skips assertions).
  if job mutant cover 170 spi_peripheral_cover spi_peripheral_cover.v; then
    if job mutant bmc 170 spi_peripheral_cover spi_peripheral_cover.v; then echo "mutant passes the scripted traffic: $edit"; exit 1; fi
  fi
  grep -q "Assert failed\|Unreached cover" mutant.log || { echo "mutant run on the traffic did not finish: $edit"; exit 1; }
  echo "mutant rejected, with a counterexample: $edit"
done
rm -f mutant.sm mutant.sby; rm -rf mutant
