#!/bin/sh
# Critical-path variants of the engine, measured on one engine_block (32 states).
cd "$(dirname "$0")/.."
. explore/files.sh
python explore/variants/make_engine.py || exit 1
M="python explore/measure.py"
$M engine_block $BLOCK -p AB=5 -p W=51 --label "today" --path
for v in onehot lateselect twophase flags; do
  $M engine_block $(echo $BLOCK | sed "s|src/engine_slice.v|explore/out/engine_$v.v|") -p AB=5 -p W=51 --label "$v" --path
done
$M engine_block $(echo $BLOCK | sed "s|src/engine_slice.v|explore/out/engine_flagsreg.v|") -p AB=5 -p W=51 --label "flags, crc_ok registered"
for b in block_txreg block_rxreg block_both; do
  $M engine_block $(echo $BLOCK | sed "s|src/engine_block.v|explore/out/engine_$b.v|") -p AB=5 -p W=51 --label "$b" --path
done
for v in onehot lateselect; do
  $M engine_block $(echo $BLOCK | sed "s|src/engine_block.v|explore/out/engine_block_both.v|;s|src/engine_slice.v|explore/out/engine_$v.v|") -p AB=5 -p W=51 --label "block_both + $v" --path
done
