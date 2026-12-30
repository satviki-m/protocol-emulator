#!/bin/sh
# Prove that a clean UART signal is recognised: it is always measured right (clean_uart_proof.v), that loads the right
# receiver (clean_load_proof.v), and with it the signal is never found wrong and becomes known (clean_watch_proof.v).
# Many independent jobs; drift.v is a lemma for the first and the last.
# Then broken copies must fail. sim_*.v show with real signals that what is assumed can be met.
# Usage: ./run.sh [SBY_BIN]    JOBS (default: the number of processors) run at a time.
set -e
cd "$(dirname "$0")"
sby=${1:-yowasp-sby}
jobs=${JOBS:-$(nproc 2>/dev/null || echo 4)}
# proof (measure, watch, load) : goal : the groups of the clock before that it needs
goals="measure:1:1 5 6 9 14 19 20
measure:2:all
measure:3:all
measure:4:all
measure:5:all
measure:6:1 5 6 9 14 19 20
measure:7:all
measure:8:8 15
measure:9:5 8 9
measure:10:1 5 8 9 10 17 18 23
measure:11:1 5 8 10 11 21 22 23
measure:12:all
measure:13:1 5 13 23
measure:14:all
measure:15:8 15
measure:16:1 5 10 16 23
measure:17:8 15 17
measure:18:1 5 10 16 18 23
measure:19:1 5 9 14 19 20
measure:20:5 8 9 17
measure:21:5 13 23
measure:22:1 5 8 10 22 23
measure:23:1 5 23
watch:1:all
watch:2:all
watch:3:all
watch:4:all
watch:5:all
watch:6:all
watch:7:all
watch:8:all
watch:9:all
watch:10:all
watch:11:3 4 5 6 7 10 11 17 18
watch:12:all
watch:13:all
watch:14:all
watch:15:all
watch:16:all
watch:17:3 4 5 6 7 10 11 17 18
watch:18:3 5 18
load:1:all"
prove() {                         # directory of the design, goals such as measure1 (default: all)
  src=$1; shift
  rm -rf work; mkdir -p work
  printf '%s\n' "$goals" | while IFS=: read -r proof goal needs; do
    [ $# = 0 ] || case " $* " in *" $proof$goal "*) ;; *) continue ;; esac
    mask=0
    if [ "$needs" = all ]; then mask=$(((1 << 23) - 1)); else for n in $needs; do mask=$((mask | 1 << (n - 1))); done; fi
    [ $proof = watch ] && mask=$((mask & ((1 << 18) - 1)))
    sed "s#DEFINES#-DGOAL=$goal -DNEEDS=$mask#; s#\.\./\.\./src#$src#; s#^\([a-z_]*\.v\)\$#../\1#" \
      $proof.sby.in > work/$proof$goal.sby
  done
  if [ $# = 0 ]; then
    for part in 1 2 3 4 5 6 7 8 9 10; do
      printf '[options]\nmode prove\ndepth 2\n\n[engines]\nsmtbmc z3\n\n[script]\n%s\nprep -top drift\n\n[files]\n../drift.v\n' \
        "read -formal -DPART=$part drift.v" > work/drift_$part.sby
    done
  fi
  (cd work && ls *.sby | xargs -P "$jobs" -I{} sh -c "$sby -f {} > {}.log 2>&1 || echo {} >> failed")
  if [ -e work/failed ]; then return 1; fi
  [ "$(grep -l 'DONE (PASS' work/*.log | wc -l)" = "$(ls work/*.sby | wc -l)" ]
}
prove ../../../src || { echo "not proved:"; cat work/failed; exit 1; }
echo "all $(ls work/*.sby | wc -l) goals proved"
mutant() {                        # file, sed-expression, goals that must fail
  f=$1 m=$2; shift 2
  mkdir -p broken; cp ../../src/detect_measure.v ../../src/autodetect.v ../../src/autodetect_rom.v broken/
  sed "$m" ../../src/$f > broken/$f
  if cmp -s ../../src/$f broken/$f; then echo "mutant did not apply: $m"; exit 1; fi
  if prove ../broken "$@"; then echo "mutant passes: $m"; exit 1; fi
  grep -q "Assert failed" work/*.log || { echo "mutant run did not finish: $m"; exit 1; }
  echo "mutant rejected: $m"
}
# what the loading proof assumes can be met: the controller gets as far as the signature
rm -rf work; mkdir -p work
sed 's#\.\./\.\./src#../../../src#; s#^\([a-z_]*\.v\)$#../\1#; s/^mode prove/mode cover/; s/^depth .*/depth 45/' load.sby.in > work/cover.sby
(cd work && $sby -f cover.sby > cover.log 2>&1) || { echo "not reachable"; tail -5 work/cover.log; exit 1; }
echo "the loading proof is not vacuous"
if command -v iverilog > /dev/null; then                       # what the other two assume, met by real signals
  for p in measure:uart watch:watch; do
    iverilog -g2012 -DGOAL=1 -DNEEDS=0 -s sim -o work/sim.vvp sim_${p%:*}.v clean_${p#*:}_proof.v drift.v ../../src/detect_measure.v 2> /dev/null
    for x in "60 1 60" "520 5 524" "1300 20 1320"; do
      set -- $x
      vvp work/sim.vvp +T=$1 +D=$2 +U=$3 | grep "^T=" | tee work/sim.log
      grep -q "assumptions: 0" work/sim.log || { echo "the simulated signal breaks the rules of the $p proof"; exit 1; }
    done
  done
fi
mutant detect_measure.v "s/(learn \&\& wa < unit_r) ? wa/(learn) ? wa/" measure1                 # the latest pulse, not the shortest
mutant detect_measure.v "s/+ 23'd4;/+ 23'd12;/" measure1                                        # the average is rounded too far up
mutant detect_measure.v "s/half_up   = {sub, 1'b0} >= {1'b0, unit_r}/half_up   = 1'b0/" measure14 watch12  # pulses are counted short
mutant detect_measure.v "s/PAUSE_UNITS *= [^;,]*/PAUSE_UNITS = 7'd9/" measure2 measure7           # nine zeros taken for a pause
mutant detect_measure.v "s/localparam \[3:0\] LAST = f + 6;/localparam [3:0] LAST = f + 7;/" measure7 measure12  # frames one bit too long
mutant autodetect.v "s/parity_frame ? 4'd3 : 4'd2/4'd3/" load1                      # seven data bits
mutant autodetect.v "s/standard_period <= rate_period;/standard_period <= rate_period + 16'd1;/" load1  # one clock per tick too slow
mutant autodetect.v "s/{1'b0, unit, 3'b000} + {3'b000, unit, 1'b0}/{1'b0, unit, 3'b000}/" load1  # starts after 8 bits of rest
rm -rf broken work
