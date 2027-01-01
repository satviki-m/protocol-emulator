#!/bin/sh
# Prove that the detector calls a protocol known only while the frames on the wires obey its rules, for any signal
# (known_proof.v); that good frames of every kind are reached; and that the proof fails for broken copies. (A broken
# copy goes wrong only after many frames, too far for a trace from reset: what must fail is the induction step, which
# passes for the real one.)
# Usage: ./run.sh [SBY_BIN]
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
$sby -f known.sby
mkdir -p broken
mutant() {                        # sed-expression
  sed "$1" ../../src/detect_measure.v > broken/detect_measure.v
  if cmp -s ../../src/detect_measure.v broken/detect_measure.v; then echo "mutant did not apply: $1"; exit 1; fi
  sed '/^\[tasks\]/,/^$/d; /^\(uart\|spi\|i2c\|can\|cover\): /d; s/^prove: //; s#\.\./\.\./src/detect_measure\.v#broken/detect_measure.v#' \
    known.sby > mutant.sby
  if $sby -f mutant.sby > mutant.log 2>&1; then echo "mutant passes: $1"; exit 1; fi
  grep -q "Assert failed" mutant.log || { echo "mutant run did not finish: $1"; exit 1; }
  echo "mutant rejected: $1"
}
mutant "s/ || (!pause \&\& !near)//"                       # an edge off the grid
mutant "s/KNOWN_FRAMES = 5'd15/KNOWN_FRAMES = 5'd14/"
mutant "s/KNOWN_BURSTS = 5'd4/KNOWN_BURSTS = 5'd3/"
mutant "s/can_good  = got_r\[1:0\] == 2'b01/can_good  = got_r[0]/"                 # a stuffing error
mutant "s/end_good   = stop_good \&\& (/end_good   = (/"                           # no stop bit
mutant "s/ || odd == want_odd)/ || 1'b1)/"                                       # wrong parity
mutant "s/same <= differs == 8'd0/same <= differs != 8'd1/"                                   # another byte
mutant "s/(late \&\& !restarts)/(late \&\& restarts)/"                               # data moving in the wrong half
mutant "s/(much_shorter\[ci\] || /(/"                                           # a short clock pulse
mutant "s/ \&\& burst\[p\] != 5'd2;/;/"                                           # a lone clock pulse
mutant "s/^      count <= 0;\$/      count <= count;/"                            # not taken back
mutant "s/ || no_break//"                                                        # low past the stop bit, but not for 12 bits
mutant "s/BREAK_UNITS = 7'd12/BREAK_UNITS = 7'd11/"
mutant "s/ \&\& units == {3'd0, watch_frame} + 6'd6;/;/"                            # no stop bit after other bits
rm -rf broken mutant mutant.sby mutant.log
