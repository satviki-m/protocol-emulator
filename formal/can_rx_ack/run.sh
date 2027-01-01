#!/bin/sh
# Compile programs/can_frame_rx_ack.sm and prove where it delivers each byte and that it acknowledges exactly the good
# frames, for one bit time right after the CRC delimiter. Usage: ./run.sh [SBY_BIN]
# (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
TOP=can_rx_ack_proof
PROG=../../programs/can_frame_rx_ack.sm
EXTRA=frames.vh
CONNECT="connect -set p_crc_ok dut.rx_crc_ok"
MDEPTH=350
. ../progkit/lib.sh

compile $PROG
python frames.py frames.vh || exit 1
prove
# the scripted frames, checked on the bus: a good frame (with and without a stuff bit before the delimiter) is
# acknowledged in the ACK slot, a CRC error and a stuffing error are not
for fr in GOOD PLAIN BADCRC STUFFEND; do
  job frame bmc $MDEPTH -DSPEC_ONLY -DF_$fr; rc=$?; printf "%s: " $fr; show frame; [ $rc = 0 ] || exit 1
done
job cover cover $MDEPTH -DCOVER -DSPEC_ONLY; rc=$?; show cover; [ $rc = 0 ] || exit 1     # non-vacuity

# Mutants (each must give a counterexample on one scripted frame): a stuffing error at the delimiter ignored, a CRC
# error ignored, the ACK a tick late, a tick short, a tick long, never released, and the delimiter taken a bit late.
mutant 's/on stuff_error -> QL;  on crc_ok -> ACK;  else -> QL/on crc_ok -> ACK;  else -> QL/' -DF_STUFFEND
mutant 's/on stuff_error -> QL;  on crc_ok -> ACK;  else -> QL/on stuff_error -> QL;  else -> ACK/' -DF_BADCRC
mutant '/state AW/s/dwell 1/dwell 2/'
mutant '/state ACK /s/dwell 7/dwell 6/'
mutant '/state ACK /s/dwell 7/dwell 8/'
mutant 's/state ACKE  { dwell 0; pins line=1;/state ACKE  { dwell 0;/'
mutant 's/push_status; c0 = 1;/push_status; c0 = 2;/' -DF_PLAIN
clean_mutants
