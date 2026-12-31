#!/bin/sh
# The SRAM side of the long transmit queue (src/queue_sram.v): two bytes per 16-bit word of the SRAM block behave as the
# byte memory that formal/sram_fifo assumes. The proof, the cover, and broken copies that must fail.
# Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}

job() {  # name mode depth source_dir
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    printf 'read_verilog -formal sram_block.v\nread_verilog -formal queue_sram.v\nread_verilog -formal queue_sram_proof.v\n'
    printf 'hierarchy -top queue_sram_proof\nproc\nflatten\ncd queue_sram_proof\n'
    printf 'connect -set dut.sram.at chosen[10:1]\nconnect -set p_word dut.sram.word\ncd ..\nprep -top queue_sram_proof\n\n'
    printf '[files]\nsram_block.v\n%s/queue_sram.v\nqueue_sram_proof.v\n' $4
  } > $1.sby
  $SBY -f $1.sby > $1.log 2>&1
}
show() { echo "$1: $(grep -E "DONE \(|Assert failed|Unreached|ERROR" $1.log | sed "s/SBY [0-9:]* //" | tr '\n' ' ')"; }

bad=0
job prove prove 4 ../../src || bad=1; show prove
job reach cover 8 ../../src || bad=1; show reach

# broken copies: each must give a counterexample
n=0
for edit in \
  "s/A_BM(addr\[0\] ? 16'hFF00 : 16'h00FF)/A_BM(addr[0] ? 16'h00FF : 16'hFF00)/" \
  "s/A_BM(addr\[0\] ? 16'hFF00 : 16'h00FF)/A_BM(16'hFFFF)/" \
  "s/assign rdata = high ? word\[15:8\] : word\[7:0\];/assign rdata = high ? word[7:0] : word[15:8];/" \
  "s/if (read) high <= addr\[0\];/high <= addr[0];/" \
  "s/A_ADDR(addr\[10:1\])/A_ADDR(addr[9:0])/" \
  "s/A_MEN(write || read)/A_MEN(read)/" \
  "s/A_DIN({wdata, wdata})/A_DIN({8'd0, wdata})/" \
  ; do
  n=$((n + 1)); mkdir -p mutant$n
  sed "$edit" ../../src/queue_sram.v > mutant$n/queue_sram.v
  if cmp -s ../../src/queue_sram.v mutant$n/queue_sram.v; then echo "mutant did not apply: $edit"; bad=1; continue; fi
  job mutant_run$n bmc 8 mutant$n
  if grep -q "DONE (FAIL" mutant_run$n.log; then echo "mutant rejected: $edit"
  else echo "MUTANT NOT REJECTED: $edit"; bad=1; fi
done
rm -rf mutant[0-9]* mutant_run*
exit $bad
