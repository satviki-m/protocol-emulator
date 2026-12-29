#!/bin/sh
# SPI modes 1 to 3, master and peripheral: each program against the rules of its mode, and broken copies of each.
# The masters use the monitor of ../spi_master, peripheral mode 2 the one of ../spi_peripheral (with the clock inverted),
# peripheral modes 1 and 3 spi_cpha1_proof.v. Usage: ./run.sh [SBY_BIN]
# PARTS chooses some of them: m1 m2 m3 for the masters, p1 p2 p3 for the peripherals.
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
PARTS=${PARTS:-m1 m2 m3 p1 p3 p2}
chosen() { case " $PARTS " in *" $1 "*) ;; *) return 1 ;; esac; }
. ../progkit/lib.sh

# job() of progkit, with the defines of the mode added
eval "$(sed -n '/^job() {/,/^}/p' ../progkit/lib.sh | sed 's/^job()/plain_job()/')"
job() { plain_job $1 $2 $3 "$MODE $4" $5 $6; }

cp ../spi_master/spi_proof.v ../spi_peripheral/spi_peripheral_proof.v .
# the scripted controller and the proof it drives, in one file
cat ../spi_peripheral/spi_peripheral_proof.v ../spi_peripheral/spi_peripheral_cover.v > spi_peripheral_cover.v

for m in 1 2 3; do
  chosen m$m || continue
  case $m in 1) MODE="-DCPHA" ;; 2) MODE="-DCPOL" ;; 3) MODE="-DCPOL -DCPHA" ;; esac
  echo "== master, mode $m"
  TOP=spi_proof; EXTRA=invariants.vh; MDEPTH=90
  PROG=../../programs/spi_master_mode$m.sm
  compile $PROG
  python ../../sw/compiler/invgen.py $PROG invariants.vh || exit 1
  prove 8
  cover 90
  # MISO taken on the other edge and MOSI never put out, seven bits, least significant bit first, the clock resting at
  # the wrong level
  if [ $m = 2 ]; then first=SETUP second=SAMPLE; else first=LEAD second=TRAIL; fi
  mutant "/state $first /s/shift_out_msb;/shift_out_msb; sample;/;/state $second /s/sample;//;s/shift_out_msb; sample;/sample;/"
  mutant '/state ASSERT /s/c0 = 8/c0 = 7/'
  mutant "/state $first /s/shift_out_msb/shift_out/"
  mutant "/state IDLE /s/sck=$((m / 2))/sck=$((1 - m / 2))/"
done

EXTRA=
for m in 1 3; do
  chosen p$m || continue
  if [ $m = 1 ]; then MODE= ; else MODE="-DCPOL"; fi
  echo "== peripheral, mode $m"
  TOP=spi_cpha1_proof; MDEPTH=170
  PROG=../../programs/spi_peripheral_mode$m.sm
  compile $PROG
  prove
  cover 170
  # the reply goes out LSB first, seven bits, the byte is not handed over, MOSI taken on the leading edge
  mutant '/state NEXT /s/shift_out_msb/shift_out/'
  mutant '/state FIRST/s/c0 = 8/c0 = 7/'
  mutant '/state DONE /s/push;//'
  mutant '/state BIT /s/sample;//;/state NEXT /s/shift_out_msb;/sample;/'
done

if chosen p2; then
echo "== peripheral, mode 2"
MODE="-DCPOL"; TOP=spi_peripheral_proof; MDEPTH=170
PROG=../../programs/spi_peripheral_mode2.sm
compile $PROG
prove
TOP=spi_peripheral_cover
cover 170
job bounded bmc 170; rc=$?; show bounded; [ $rc = 0 ] || exit 1      # cover mode does not check assertions
mutant '/state NEXT /s/shift_out_msb/shift_out/'
mutant '/state EMPTY/s/c0 = 8/c0 = 7/'
mutant '/state DONE /s/push;//'
mutant '/state FIRST/s/shift_out_msb;//'
fi
clean_mutants
rm -f spi_proof.v spi_peripheral_proof.v spi_peripheral_cover.v
