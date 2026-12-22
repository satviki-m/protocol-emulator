#!/bin/sh
# Compile programs/i2c_master.sm and prove every command against the pin rules of I2C, for any bus behaviour.
# The proof takes about 7 minutes.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=i2c_full_proof
PROG=../../programs/i2c_master.sm
MDEPTH=250
. ../progkit/lib.sh

compile $PROG
prove
cover 100

# Mutants: seven data bits, the ACK and NACK swapped, SDA not released for the ACK, clock stretching ignored during a
# write, a short SCL low time. The command byte repeated on the input picks what runs: 2 is "write the byte 2".
mutant '/state WL /s/c0 = 8/c0 = 7/' "-DTXV=8'h02"
mutant 's/on c1_zero -> MA;  else -> MN/on c1_zero -> MN;  else -> MA/' "-DTXV=8'h03"
mutant '/state AK /s/pins sck=0 line=1/pins sck=0/' "-DTXV=8'h02"
mutant '/state BR /,+1s/on in2_low -> BR;  else -> BH/else -> BH/' "-DTXV=8'h02 -DSTRETCH"
mutant '/state B  /s/dwell 3/dwell 2/' "-DTXV=8'h02"
clean_mutants
