#!/bin/sh
# Compile programs/servo_rx.sm and prove one correct byte per input pulse.
# Usage: ./run.sh [SBY_BIN]   (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=servo_rx_proof
PROG=../../programs/servo_rx.sm
MDEPTH=40
CONNECT='connect -set s_q \dut.miso_q
connect -set s_t \dut.timer
connect -set s_w \dut.width'
. ../progkit/lib.sh

compile $PROG
prove
cover 40

# Mutants: the falling edge ignored for the rising one, the sampled bits pushed instead of the width, the pulse ended
# while still high.
mutant 's/on in_high -> HIGH;  else -> LOW/on in_low -> HIGH;  else -> LOW/'
mutant 's/push_time/push/'
mutant 's/on in_low -> END;  else -> HIGH/on in_high -> END;  else -> HIGH/'
clean_mutants
