#!/bin/sh
# Whole-chip area against engine count and table depth, with flip-flop and latch tables.
cd "$(dirname "$0")/.."
. explore/files.sh
mkdir -p explore/out
LATCH="s|src/table_mem.v|explore/variants/table_mem_latch.v|"
for n in ${NLIST:-2 3 4}; do
  for ab in ${ABLIST:-5 4}; do
    sed "s/localparam N  = 2;/localparam N  = $n;/; s/localparam AB = 5;/localparam AB = $ab;/" src/project.v > explore/out/project_${n}_$ab.v
    files=$(echo $CHIP | sed "s|src/project.v|explore/out/project_${n}_$ab.v|")
    python explore/measure.py tt_um_protocol_emulator $files --label "$n engines, $((1<<ab)) states, flip-flop"
    python explore/measure.py tt_um_protocol_emulator $(echo $files | sed "$LATCH") --label "$n engines, $((1<<ab)) states, latch"
  done
done
