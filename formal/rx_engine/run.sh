#!/bin/sh
# Prove the engine's receive path against a reference receiver, for any program table. Usage: ./run.sh [SBY_BIN]
set -e
cd "$(dirname "$0")"
${1:-yowasp-sby} -f rx_engine.sby
${1:-yowasp-sby} -f rx_engine_cover.sby   # non-vacuity
