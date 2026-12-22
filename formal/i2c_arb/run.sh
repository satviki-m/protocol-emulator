#!/bin/sh
# Compile programs/i2c_master_arb.sm, generate (branching) invariants, prove against the spec monitor, cover ACK, NACK and lost arbitration.
set -e
cd "$(dirname "$0")"
python ../../sw/compiler/smc.py ../../programs/i2c_master_arb.sm table.vh
python ../../sw/compiler/invgen.py --count-rises ../../programs/i2c_master_arb.sm invariants.vh
${1:-yowasp-sby} -f i2c_arb_prove.sby
${1:-yowasp-sby} -f i2c_arb_cover.sby
