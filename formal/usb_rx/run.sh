#!/bin/sh
# Compile the USB low-speed token receivers and prove what they deliver, and where in the packet. Usage: ./run.sh [SBY_BIN]
cd "$(dirname "$0")"
SBY=${1:-yowasp-sby}

job() {  # name mode depth top define extra_file
  cat > $1.sby <<EOT
[options]
mode $2
depth $3

[engines]
smtbmc z3

[script]
read_verilog -formal crc_serial.v
read_verilog -formal stuff_tracker.v
read_verilog -formal nrzi_encoder.v
read_verilog -formal tx_pipeline.v
read_verilog -formal bit_destuffer.v
read_verilog -formal nrzi_decoder.v
read_verilog -formal rx_pipeline.v
read_verilog -formal engine_slice.v
read_verilog -formal $5 usb_rx_proof.v
${6:+read_verilog -formal $6}
prep -flatten -top $4

[files]
../../src/crc_serial.v
../../src/stuff_tracker.v
../../src/nrzi_encoder.v
../../src/tx_pipeline.v
../../src/bit_destuffer.v
../../src/nrzi_decoder.v
../../src/rx_pipeline.v
../../src/engine_slice.v
usb_rx_proof.v
table.vh
$6
${6:+vector.vh}
EOT
  $SBY -f $1.sby > $1.log 2>&1
}
show() { grep -E "DONE \(|Assert failed|Unreached" $1.log | sed "s/SBY [0-9:]* //"; }
compile() { python ../../sw/compiler/smc.py "$1" table.vh || exit 1; }
rejects() {  # program sed-expression define
  sed "$2" $1 > mutant.sm
  if cmp -s mutant.sm $1; then echo "mutation did not apply: $2"; exit 1; fi
  compile mutant.sm
  if job mutant prove 4 usb_rx_proof "$3"; then echo "mutant was proved: $2"; exit 1; fi
  grep -q "DONE (FAIL\|DONE (UNKNOWN" mutant.log || { echo "mutant run did not finish: $2"; exit 1; }
  echo "mutant rejected: $2"
  # UNKNOWN only says the induction step broke: require a counterexample on the scripted packet too
  # (not for a mutant marked `proof-only`: it behaves like the real program on every well-formed packet)
  if [ "$4" = proof-only ]; then return; fi
  if job mutant cover 320 usb_rx_cover "$3" usb_rx_cover.v; then
    if job mutant bmc 320 usb_rx_cover "$3" usb_rx_cover.v; then echo "mutant passes the scripted packet: $2"; exit 1; fi
  fi
  grep -q "Assert failed\|Unreached cover" mutant.log || { echo "mutant run on the packet did not finish: $2"; exit 1; }
  echo "mutant rejected, with a counterexample: $2"
}

python ../../sw/model/usb_token.py IN 0x7F 0xF vector.vh      # this token needs a stuff bit
for v in rx rx_eop; do
  prog=../../programs/usb_ls_token_$v.sm
  def=; [ $v = rx_eop ] && def=-DEOP
  compile $prog
  job prove_$v prove 4 usb_rx_proof "$def"; rc=$?; show prove_$v; [ $rc = 0 ] || exit 1
  # the plain receiver has no end-of-packet state: its packet ends before the SE0 of the vector
  job cover_$v cover 320 usb_rx_cover "$def" usb_rx_cover.v; rc=$?; show cover_$v; [ $rc = 0 ] || exit 1
  # the same harness bounded: SymbiYosys does not check assertions in cover mode, and the harness has some
  job bounded_$v bmc 320 usb_rx_cover "$def" usb_rx_cover.v; rc=$?; show bounded_$v; [ $rc = 0 ] || exit 1

  # The proof must fail for a broken program (otherwise it proves nothing).
  rejects $prog '/state D1 /s/recv_data/recv_raw/' "$def"       # the first field bits are left out of the CRC
  rejects $prog '/state P2 /s/c0 = 8/c0 = 7/' "$def"            # the third byte is delivered one bit early
  [ $v = rx_eop ] && rejects $prog 's/on se0 -> ST;/on in_low -> ST;/' "$def" proof-only   # status on D- low alone, not SE0
done
rm -f mutant.sm mutant.sby; rm -rf mutant
