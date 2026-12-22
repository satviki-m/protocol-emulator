# Shared by the program proofs in formal/{ws2812,hc595,servo,i2c_full,...}/run.sh, which source it from their own folder.
# Set TOP (proof module, file TOP.v) and PROG first; optional: EXTRA (more include files), CONNECT (yosys commands that
# wire proof signals to engine registers), MDEPTH (clocks searched for a counterexample on a mutant).
#
# A broken program counts as caught only with a counterexample from reset (DONE (FAIL)) against the specification:
# mutants run as a bounded check with -DSPEC_ONLY, which leaves out the induction invariants, so an invariant that
# merely stops holding cannot reject a mutant.
RTL="crc_serial.v stuff_tracker.v nrzi_encoder.v tx_pipeline.v bit_destuffer.v nrzi_decoder.v rx_pipeline.v engine_slice.v"

job() {  # name mode depth [define]
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    for f in $RTL; do echo "read_verilog -formal $f"; done
    echo "read_verilog -formal $4 $5 $6 $TOP.v"
    if [ -n "$CONNECT" ]; then
      printf 'hierarchy -top %s\nproc\nflatten\ncd %s\n%s\ncd ..\nprep -top %s\n' $TOP $TOP "$CONNECT" $TOP
    else
      echo "prep -flatten -top $TOP"
    fi
    printf '\n[files]\n'
    for f in $RTL; do echo "../../src/$f"; done
    printf '%s\n' $TOP.v table.vh $EXTRA; } > $1.sby
  $SBY -f $1.sby > $1.log 2>&1
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }
prove() { job prove prove ${1:-4}; rc=$?; show prove; [ $rc = 0 ] || exit 1; }
cover() { job cover cover $1 -DCOVER; rc=$?; show cover; [ $rc = 0 ] || exit 1; }     # non-vacuity
mutant() {  # sed expression [defines]: the specification must have a counterexample on the broken program
  sed "$1" $PROG > mutant.sm
  if cmp -s mutant.sm $PROG; then echo "mutation did not apply: $1"; exit 1; fi
  compile mutant.sm
  if job mutant bmc $MDEPTH -DSPEC_ONLY $2; then echo "no counterexample within $MDEPTH clocks: $1"; exit 1; fi
  grep -q "DONE (FAIL" mutant.log || { echo "mutant run did not finish: $1"; show mutant; exit 1; }
  echo "mutant rejected: $1"
}
clean_mutants() { rm -f mutant.sm mutant.sby; rm -rf mutant; }
