#!/bin/sh
# Table and FIFO storage variants. Run from anywhere; set YOSYS if yowasp-yosys is not on PATH.
cd "$(dirname "$0")/.."
. explore/files.sh
M="python explore/measure.py"
echo "# table_mem alone, 32 x 51"
$M table_mem src/table_mem.v -p NS=32 -p W=51 -p AB=5 --label "flip-flops (today)"
$M table_mem explore/variants/table_mem_latch.v -p NS=32 -p W=51 -p AB=5 --label "latches"
echo "# FIFO alone, 8 bytes"
$M byte_fifo src/byte_fifo.v --label "flip-flops (today)"
$M byte_fifo explore/variants/byte_fifo_latch.v --label "latches"
echo "# whole chip"
$M tt_um_protocol_emulator $CHIP --label "today"
$M tt_um_protocol_emulator $(echo $CHIP | sed 's|src/table_mem.v|explore/variants/table_mem_latch.v|') --label "latch tables"
$M tt_um_protocol_emulator $(echo $CHIP | sed 's|src/table_mem.v|explore/variants/table_mem_latch.v|;s|src/byte_fifo.v|explore/variants/byte_fifo_latch.v|') --label "latch tables + latch FIFOs"
