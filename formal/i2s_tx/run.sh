#!/bin/sh
# Compile programs/i2s_tx.sm and prove the bit clock, word select and data.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=i2s_tx_proof
PROG=../../programs/i2s_tx.sm
MDEPTH=90
CONNECT='connect -set s_cnt \dut.sh_count'
. ../progkit/lib.sh

compile $PROG
prove
cover 90

# Mutants: WS changing with the sample rather than a bit early, 15-bit samples on the right, data changed with BCK high.
mutant '/state LZL/s/pins sck=0 cs=1;/pins sck=0;/; /state RL /s/pins sck=0;/pins sck=0 cs=1;/'
mutant '/state LZH/s/c0 = 15/c0 = 14/'
mutant '/state LH /s/pins sck=1;/pins sck=1; send_data;/'
clean_mutants
