#!/bin/sh
# Compile programs/spi_master_mode0.sm, generate invariants, prove against the spec monitor, cover-check.
set -e
cd "$(dirname "$0")"
python ../../sw/compiler/smc.py ../../programs/spi_master_mode0.sm table.vh
python ../../sw/compiler/invgen.py ../../programs/spi_master_mode0.sm invariants.vh
${1:-yowasp-sby} -f spi_prove.sby
${1:-yowasp-sby} -f spi_cover.sby
