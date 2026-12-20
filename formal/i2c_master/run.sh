#!/bin/sh
# Compile programs/i2c_master_write1.sm, generate (branching) invariants, prove against the spec monitor, cover both paths.
set -e
cd "$(dirname "$0")"
python ../../sw/compiler/smc.py ../../programs/i2c_master_write1.sm table.vh
python ../../sw/compiler/invgen.py --count-rises ../../programs/i2c_master_write1.sm invariants.vh
${1:-yowasp-sby} -f i2c_prove.sby
${1:-yowasp-sby} -f i2c_cover.sby
