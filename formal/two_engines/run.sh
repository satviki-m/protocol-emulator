#!/bin/sh
# Two copies of the chip: prove that neither engine can disturb the other (see two_engines_proof.v), both ways round,
# and that the proof fails for planted bugs in the shared logic. Usage: ./run.sh [SBY_BIN]
# (needs yosys, yosys-smtbmc and z3 on PATH)
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}
RTL="project.v host_regs.v engine_block.v engine_slice.v tick_gen.v table_mem.v byte_fifo.v sram_fifo.v pin_matrix.v
     tx_pipeline.v crc_serial.v stuff_tracker.v nrzi_encoder.v rx_pipeline.v bit_destuffer.v nrzi_decoder.v tx_gate.v"

probes() {  # copy (A or B), prefix, engine WHO
  for s in addr wdata wr:wr_pulse rd:rd_pulse load; do
    echo "connect -nounset -set $2_${s%%:*} $1.host.${s#*:}"
  done
  echo "connect -nounset -set $2_rdata $1.bus_rdata"
  for s in sel staging tbl_state; do echo "connect -nounset -set $2_$s $1.regs.$s"; done
  echo "connect -nounset -set $2_od $1.open_drain[$3]"
  for s in rx_had rst_sync active; do echo "connect -nounset -set $2_$s $1.$s"; done
  # each pin number probed on its own (connect -nounset: a plain -set also cuts the aliases of a net)
  o=$((1 - $3))
  for k in 0 1 2; do
    echo "connect -nounset -set $2_w$k $1.out_pin[$((($3*3+k)*5+4)):$((($3*3+k)*5))]"
    echo "connect -nounset -set $2_o$k $1.out_pin[$(((o*3+k)*5+4)):$(((o*3+k)*5))]"
  done
  echo "connect -nounset -set $2_wi $1.in_pin[$(($3*10+4)):$(($3*10))]"
  echo "connect -nounset -set $2_wj $1.in_pin[$(($3*10+9)):$(($3*10+5))]"
  echo "connect -nounset -set $2_ws $1.select_pin[$(($3*5+4)):$(($3*5))]"
  for s in rst_n enable stuff_en nrzi_en resync_en half pulse_rx stuff_cfg crc_cfg period match_cfg pulse_long \
           pulse_timeout tbl_we tx_push rx_pop fifo_clear tbl_waddr tbl_wdata tx_byte irq_level pin_in pin_in2 deselect; do
    echo "connect -nounset -set $2_i_$s $1.engines[$3].blk.$s"
  done
}

job() {  # name mode depth src-dir who defines...
  name=$1 mode=$2 depth=$3 src=$4 who=$5; shift 5
  other=$((1 - who))
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $mode $depth
    echo "read_verilog stubs.v"
    for f in $RTL; do echo "read_verilog $f"; done                  # without their own FORMAL checks
    echo "read_verilog -formal -DWHO=$who $* two_engines_proof.v"
    printf 'hierarchy -top two_engines_proof\nproc\nflatten\ncd two_engines_proof\n'
    probes A a $who; probes B b $who
    # engine OTHER out of both copies (its outputs become free), and B's engine WHO replaced by A's
    # (cell names are "B.engines[1].blk.x" or "$flatten\B.\engines[1].blk.x")
    echo "delete c:*A.*engines?$other?.blk.* c:*B.*engines?$other?.blk.* c:*B.*engines?$who?.blk.*"
    for s in eng_line eng_sck eng_cs_n active busy rx_push rx_status rx_irq; do
      echo "connect -nounset -set B.$s[$who] A.$s[$who]"
    done
    echo "connect -nounset -set B.rx_head[$((who*8+7)):$((who*8))] A.rx_head[$((who*8+7)):$((who*8))]"
    echo "connect -nounset -set B.rx_data[$((who*8+7)):$((who*8))] A.rx_data[$((who*8+7)):$((who*8))]"
    echo "connect -nounset -set B.fifo_flags[$((who*5+4)):$((who*5))] A.fifo_flags[$((who*5+4)):$((who*5))]"
    # both copies power up the same: every flip-flop and memory word starts at 0
    # list what has no driver now (run.sh checks that it is only OTHER's outputs), then make that free
    printf 'cd ..\ncheck\nmemory -nomap\nmemory_map\nsetundef -undriven -anyseq\nsetundef -zero -init\nprep -top two_engines_proof\n'
    printf '\n[files]\nstubs.v\ntwo_engines_proof.v\n'
    for f in $RTL; do echo "$src/$f"; done; } > $name.sby
  $SBY -f $name.sby > $name.log 2>&1; rc=$?
  # Only engine OTHER's outputs may be left without a driver: anything else would be a probe that lost its connection.
  stray=$(grep "has no driver" $name.log | grep -v -E "engines\\[$other\\]|\\.(eng_line|eng_sck|eng_cs_n|active|busy|rx_head|fifo_flags|rx_push|rx_status|rx_data|rx_irq|mem_write|mem_read|mem_addr|mem_wdata) \\[" | head -3)
  if [ -n "$stray" ]; then echo "undriven wires in $name:"; echo "$stray"; return 1; fi
  return $rc
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }

for who in 1 0; do
  job prove$who prove 4 ../../src $who; rc=$?; printf 'engine %s: ' $who; show prove$who; [ $rc = 0 ] || exit 1
done
job cover cover 30 ../../src 1 -DCOVER; rc=$?; show cover; [ $rc = 0 ] || exit 1

# Planted bugs in the shared logic, each must give a counterexample from reset: a command to one engine reaching both,
# engine 0's CTRL written whichever engine SEL picks, engine 1's receive pop gated by engine 0's "empty", engine 1
# reading engine 0's input pin number, engine 1 fed engine 0's transmit pushes, engine 1's pins using engine 0's open
# drain setting, and FIFO_STATUS showing engine 0's flags whichever engine SEL picks.
mutant() {  # file sed-expression engine
  rm -rf mutant_src; cp -R ../../src mutant_src
  sed "$2" ../../src/$1 > mutant_src/$1
  if cmp -s mutant_src/$1 ../../src/$1; then echo "mutation did not apply: $2"; exit 1; fi
  if job mutant bmc 16 mutant_src $3; then echo "no counterexample: $1 $2"; exit 1; fi
  grep -q "DONE (FAIL" mutant.log || { echo "mutant run did not finish: $1 $2"; show mutant; exit 1; }
  echo "mutant rejected: $1 $2"
}
mutant host_regs.v 's/wire mine = sel_ok \&\& (sel == e);/wire mine = sel_ok;/' 1
mutant host_regs.v 's/A_CTRL:     ctrl\[s\]     <= wdata\[4:0\];/A_CTRL:     ctrl[0]     <= wdata[4:0];/' 0
mutant project.v 's/rx_had\[k\] <= !fifo_flags\[k\*5+2\]/rx_had[k] <= !fifo_flags[2]/' 1
mutant pin_matrix.v 's/wire \[4:0\] sel1 = in_pin\[e\*10 +: 5\];/wire [4:0] sel1 = in_pin[0 +: 5];/' 1
mutant project.v 's/(e == 1 \&\& auto_move))/(e == 1 \&\& tx_push[0]))/' 1
mutant pin_matrix.v 's/open_drain = out_od\[k\/3\]/open_drain = out_od[0]/' 1
mutant host_regs.v 's/sel_flags = sel_ok ? fifo_flags\[s\*5 +: 5\]/sel_flags = sel_ok ? fifo_flags[4:0]/' 1
rm -rf mutant_src mutant mutant.sby
