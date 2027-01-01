#!/bin/sh
# The long transmit queue (src/sram_fifo.v): the proofs, the cover, and broken copies that must fail.
# Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}

job() {  # name mode depth source_dir defines [address_bits]
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $2 $3
    printf 'read_verilog -formal byte_fifo.v\nread_verilog -formal sram_fifo.v\nread_verilog -formal %s sram_fifo_proof.v\n' "$5"
    printf 'chparam -set AW %s sram_fifo_proof\n' ${6:-11}
    printf 'hierarchy -top sram_fifo_proof\nproc\nflatten\nmemory -nomap\nmemory_map\ncd sram_fifo_proof\n'
    printf 'connect -set p_wr dut.wr\nconnect -set p_rd dut.rd\nconnect -set p_fetch dut.fetch\nconnect -set p_arriving dut.arriving\n'
    printf 'connect -set p_mark dut.mark\nconnect -set p_kept dut.kept\n'
    printf 'connect -set p_front_wr dut.front.wr\nconnect -set p_front_rd dut.front.rd\nconnect -set p_front_empty dut.front.empty\n'
    for i in 0 1 2 3 4 5 6 7; do printf 'connect -set p_m%s dut.front.mem[%s]\n' $i $i; done
    printf 'cd ..\nprep -top sram_fifo_proof\n\n[files]\n../../src/byte_fifo.v\n%s/sram_fifo.v\nsram_fifo_proof.v\n' $4
  } > $1.sby
  $SBY -f $1.sby > $1.log 2>&1
}
show() { echo "$1: $(grep -E "DONE \(|Assert failed|Unreached|ERROR" $1.log | sed "s/SBY [0-9:]* //")"; }

bad=0
job queue  prove 3 ../../src ""        & a=$!
job spaced prove 6 ../../src "-DSPACED" & b=$!
job reach  cover 30 ../../src ""       & c=$!
wait $a || bad=1; wait $b || bad=1; wait $c || bad=1
show queue; show spaced; show reach

# broken copies, side by side: each must be refuted within `depth` clocks
n=0
mutant() {  # which_job depth sed_expression [address_bits]
  defines=""; [ $1 = spaced ] && defines="-DSPACED"
  n=$((n + 1)); mkdir -p mutant$n
  sed "$3" ../../src/sram_fifo.v > mutant$n/sram_fifo.v
  echo "$3" > mutant$n/what
  job mutant_run$n bmc $2 mutant$n "$defines" $4 &
}
mutant queue  14 's/store \&\& !waiting \&\& !arriving \&\& room;/store \&\& !waiting \&\& room;/'      # overtakes the byte on its way
mutant queue  14 "s/+ {3'd0, arriving} < 4'd8/< 4'd8/"                                                  # no room for what arrives
mutant queue  14 's/assign full = used\[AW\];/assign full = used[3];/'                                  # too small
mutant queue  14 's/mem_addr  = store ? wr/mem_addr  = copy ? wr/'                                      # written elsewhere
mutant queue  14 's/arriving <= copy;/arriving <= copy || direct;/'                                     # a byte twice
mutant queue  14 's/!store \&\& waiting/waiting/'                                                 # a read and a write in one clock
mutant queue  24 's/used    = wr - mark/used    = wr - rd/' 4                                            # kept bytes overwritten
mutant queue  14 's/rd       <= mark;/rd       <= rd_next;/'                                            # goes back halfway
mutant queue  14 's/(clear || rewind)/(clear)/'                                                         # old bytes in front
mutant queue  14 's/mark <= rd;/mark <= rd_next;/'                                                      # one byte too late
mutant queue  14 's/idle || !kept/!kept/'                                                               # never lets go
mutant spaced 14 's/direct  = store/direct  = 1'"'"'b0 \&\& store/'                                  # every byte takes the detour: late
wait
for k in $(seq $n); do
  what=$(cat mutant$k/what)
  if cmp -s ../../src/sram_fifo.v mutant$k/sram_fifo.v; then echo "mutant did not apply: $what"; bad=1
  elif grep -q "DONE (FAIL" mutant_run$k.log; then echo "mutant rejected: $what"
  else echo "MUTANT NOT REJECTED: $what"; bad=1; fi
done
rm -rf mutant[0-9]* mutant_run*
exit $bad
