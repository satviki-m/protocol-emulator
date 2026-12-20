#!/bin/sh
# Compile programs/uart_tx.sm and prove it against the spec monitor.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc, z3 on PATH; see experiments/E9-proof-feasibility.md)
set -e
cd "$(dirname "$0")"
python ../../sw/compiler/smc.py ../../programs/uart_tx.sm table.vh
python ../../sw/compiler/invgen.py ../../programs/uart_tx.sm invariants.vh
${1:-yowasp-sby} -f uart_tx.sby
${1:-yowasp-sby} -f uart_tx_cover.sby   # non-vacuity: a full frame is reachable
