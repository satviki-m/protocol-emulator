#!/bin/sh
# Proofs of the host side: byte FIFO, SPI slave, register map, pin matrix; then broken copies that must fail.
# Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}

job() {  # name mode depth module source_dir harness top connections...
  name=$1; mode=$2; depth=$3; mod=$4; src=$5; harness=$6; top=$7; shift 7
  { printf '[options]\nmode %s\ndepth %s\n\n[engines]\nsmtbmc z3\n\n[script]\n' $mode $depth
    printf 'read_verilog -formal %s.v\nread_verilog -formal %s %s\n' $mod "$DEFINES" $harness
    printf 'hierarchy -top %s\nproc\nflatten\nmemory -nomap\nmemory_map\ncd %s\n' $top $top
    for c in "$@"; do printf 'connect -set %s\n' "$c" | tr = ' '; done
    printf 'cd ..\nprep -top %s\n\n[files]\n%s/%s.v\n%s\n' $top $src $mod $harness
  } > $name.sby
  $SBY -f $name.sby > $name.log 2>&1
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }

FIFO="probe_rd=dut.rd"
for i in 0 1 2 3 4 5 6 7; do FIFO="$FIFO probe_m$i=dut.mem[$i]"; done
FIFO16=$FIFO                                              # the 16-byte receive queue
for i in 8 9 10 11 12 13 14 15; do FIFO16="$FIFO16 probe_m$i=dut.mem[$i]"; done
DEFINES=
SPI="p_count=dut.bit_count p_in=dut.in_shift p_out=dut.out_shift p_write=dut.is_write p_load=dut.load_pending
     p_sck=dut.sck_s p_csn=dut.csn_s p_mosi=dut.mosi_s"
REGS="p_staging=dut.staging p_sel=dut.sel"

# name mode depth module harness top connections
check() { kind=$1; name=$2; src=$3
  case $kind in
    fifo) job $name prove 4 byte_fifo      $src fifo_proof.v      fifo_proof      $FIFO ;;
    fifo16) DEFINES=-DBITS=4
          job $name prove 4 byte_fifo      $src fifo_proof.v      fifo_proof      $FIFO16; rc=$?; DEFINES=; return $rc ;;
    spi)  job $name prove 12 host_spi_slave $src spi_slave_proof.v spi_slave_proof $SPI ;;
    regs) job $name prove 3 host_regs      $src regs_proof.v      regs_proof      $REGS ;;
    pins) job $name prove 2 pin_matrix     $src pins_proof.v      pins_proof ;;
  esac
}
set -f
for k in fifo fifo16 spi regs pins; do check $k $k ../../src; rc=$?; show $k; [ $rc = 0 ] || exit 1; done
job fifo_cover cover 16 byte_fifo ../../src fifo_proof.v fifo_proof $FIFO; rc=$?; show fifo_cover; [ $rc = 0 ] || exit 1
# the cover goes through the proof harness: same RTL, assumptions and probe connections, under the instance `chk`
SPIC=$(for c in $SPI; do printf 'chk.%s=chk.%s ' "${c%=*}" "${c#*=}"; done)
{ printf '[options]\nmode cover\ndepth 240\n\n[engines]\nsmtbmc z3\n\n[script]\n'
  printf 'read_verilog -formal host_spi_slave.v\nread_verilog -formal spi_slave_proof.v\nread_verilog -formal spi_cover.v\n'
  printf 'hierarchy -top spi_cover\nproc\nflatten\ncd spi_cover\n'
  for c in $SPIC; do printf 'connect -set %s\n' "$c" | tr = ' '; done
  printf 'cd ..\nprep -top spi_cover\n\n[files]\n../../src/host_spi_slave.v\nspi_slave_proof.v\nspi_cover.v\n'
} > spi_cover.sby
$SBY -f spi_cover.sby > spi_cover.log 2>&1; rc=$?; show spi_cover; [ $rc = 0 ] || exit 1

mutant() {  # kind module sed-expression
  mkdir -p mutant
  sed "$3" ../../src/$2.v > mutant/$2.v
  if cmp -s mutant/$2.v ../../src/$2.v; then echo "mutation did not apply: $3"; exit 1; fi
  if check $1 mutant_run mutant; then echo "mutant was proved: $2 $3"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant_run.log || { echo "mutant run did not finish: $2 $3"; exit 1; }
  echo "mutant rejected: $2 $3"
}
mutant fifo byte_fifo 's/== DEPTH;/== DEPTH - 1;/'
mutant fifo byte_fifo 's/level == DEPTH;/(wr - rd) == DEPTH;/'    # the width bug this proof found
mutant fifo byte_fifo 's/if (pop \&\& !empty)/if (pop)/'
mutant fifo byte_fifo 's/overflow <= 1.b1;/overflow <= 1'"'"'b0;/'
mutant spi host_spi_slave 's/4.d15 \&\& is_write)/4'"'"'d15 \&\& (is_write || addr[0]))/'      # some reads also write
mutant spi host_spi_slave 's/sck_fall \&\& bit_count/sck_rise \&\& bit_count/'
mutant spi host_spi_slave "s/rd_pulse <= 1.b1;/rd_pulse <= 1'b0;/"
mutant regs host_regs 's/ \&\& !ctrl\[e\]\[0\];   \/\/ only while disabled/;/'
mutant regs host_regs 's/rx_pop\[e\]     = rd_pulse/rx_pop[e]     = wr_pulse/'
mutant regs host_regs 's/A_MODE:          mode\[s\]        <= wdata\[1:0\];//'      # MODE cannot be written
mutant regs host_regs 's/idle_at\[i\] <= 8.hFF;/idle_at[i] <= 8'"'"'h00;/'                    # wrong reset value
mutant regs host_regs 's/A_PIN_IN2:  pin_in2\[s\]  <= /A_PIN_IN2:  pin_in[s]   <= /'
mutant regs host_regs 's/mask_v\[i\] <= 8.hFF;/mask_v[i] <= 8'"'"'h00;/'                      # MASK resets to 0x00
mutant pins pin_matrix 's/for (k = K - 1; k >= 0; k = k - 1)/for (k = 0; k < K; k = k + 1)/'
mutant pins pin_matrix 's/ \&\& (k % 3 != 2)//'
rm -rf mutant mutant_run mutant_run.sby
