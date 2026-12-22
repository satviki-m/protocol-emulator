#!/bin/sh
# Compile programs/i2c_master.sm and prove every command against the pin rules of I2C, for any bus behaviour.
# The proof takes about 7 minutes.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PROG=../../programs/i2c_master.sm

job() {  # name mode depth
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    for f in $RTL; do echo "read_verilog -formal $f"; done
    echo "read_verilog -formal i2c_full_proof.v"
    echo "prep -flatten -top i2c_full_proof"
    printf '\n[files]\n'
    for f in $RTL; do echo "../../src/$f"; done
    printf 'i2c_full_proof.v\ntable.vh\n'; } > $1.sby
  $SBY -f $1.sby > $1.log 2>&1
}
RTL="crc_serial.v stuff_tracker.v nrzi_encoder.v tx_pipeline.v bit_destuffer.v nrzi_decoder.v rx_pipeline.v engine_slice.v"
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }
mutant() {  # sed expression: the proof must fail for the broken program
  sed "$1" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $1"; exit 1; fi
  compile mutant.sm
  if job mutant prove 4; then echo "mutant was proved: $1"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $1"; exit 1; }
  echo "mutant rejected: $1"
}

compile $PROG
job prove prove 4; rc=$?; show prove; [ $rc = 0 ] || exit 1
job cover cover 100; sed -i 's/^read_verilog -formal i2c_full_proof.v/read_verilog -formal -DCOVER i2c_full_proof.v/' cover.sby
$SBY -f cover.sby > cover.log 2>&1; rc=$?; show cover; [ $rc = 0 ] || exit 1   # non-vacuity

# Mutants: seven data bits, the ACK and NACK swapped, SDA not released for the ACK.
mutant '/state WL /s/c0 = 8/c0 = 7/'
mutant 's/on c1_zero -> MA;  else -> MN/on c1_zero -> MN;  else -> MA/'
mutant '/state AK /s/pins sck=0 line=1/pins sck=0/'
# Two more take about 5 minutes each: clock stretching ignored during a write, a short SCL low time. FULL=1 runs them.
if [ "$FULL" = 1 ]; then
  mutant '/state BR /,+1s/on in2_low -> BR;  else -> BH/else -> BH/'
  mutant '/state B  /s/dwell 3/dwell 2/'
fi
rm -f mutant.sm mutant.sby; rm -rf mutant
