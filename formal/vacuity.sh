#!/bin/sh
# Every program suite must fail for a program that does nothing. Each program's first waiting arc is turned into
# `on never`, the suite is run on that copy, and it has to end in a definitive failure: a counterexample from reset or an
# unreached cover. UNKNOWN (only the induction step no longer holds) does not count.
# Usage: formal/vacuity.sh [SBY_BIN] [suite...]      Runs in a temporary copy; the repository is not touched.
root=$(cd "$(dirname "$0")/.." && pwd)
SBY=${1:-yowasp-sby}
[ $# -gt 0 ] && shift
only=" $* "
work=$(mktemp -d)
status=0

check() {  # suite program sed-expression
  case "$only" in "  ") ;; *" $1 "*) ;; *) return ;; esac
  rm -rf "$work/c"; mkdir -p "$work/c/formal"
  cp -r "$root/src" "$root/sw" "$root/programs" "$work/c/"
  cp -r "$root/formal/$1" "$work/c/formal/"
  cp -r "$root/formal/progkit" "$work/c/formal/"   # shared by the program suites
  cp "$root"/formal/*.py "$work/c/formal/" 2>/dev/null
  p="$work/c/programs/$2.sm"
  run="$work/c/formal/$1/run.sh"
  # In these suites the induction proof cannot give a verdict on a dead program (its generated invariants no longer
  # apply), so only the progress check is run, with invariants from the original program.
  case $1 in
    uart_tx|spi_master|i2c_master|i2c_arb)
      cp "$p" "$work/c/programs/original_$2.sm"
      sed -E "/invgen.py/s#programs/$2\\.sm#programs/original_$2.sm#; /-f (uart_tx|spi_prove|i2c_prove|i2c_arb_prove)\.sby/d" "$run" > "$run.new" ;;
    spi_modes)                                                   # one program at a time; it uses its neighbours' monitors
      cp -r "$root/formal/spi_master" "$root/formal/spi_peripheral" "$work/c/formal/"
      PARTS=$(echo "$2" | sed 's/spi_\(.\).*_mode/\1/'); export PARTS
      cp "$p" "$work/c/programs/original.sm"
      sed 's/^  prove.*/  :/; /invgen.py/s#[$]PROG#../../programs/original.sm#' "$run" > "$run.new" ;;
    i2c_full) sed 's/^job prove prove.*/:/; /^# Mutants/,$d' "$run" > "$run.new" ;;
  esac
  if [ -f "$run.new" ]; then mv "$run.new" "$run"; fi    # (a new file, not sed -i, which differs between GNU and macOS)
  sed "$3" "$p" > "$p.new"
  if cmp -s "$p" "$p.new"; then echo "FAIL  $1 $2: the edit did not apply"; status=1; return; fi
  mv "$p.new" "$p"
  if sh "$work/c/formal/$1/run.sh" "$SBY" > "$work/out" 2>&1; then
    echo "FAIL  $1: passes with $2 doing nothing"; status=1; return
  fi
  cat "$work/out" "$work/c/formal/$1"/*.log > "$work/all" 2>/dev/null
  if grep -q "Unreached cover\|DONE (FAIL" "$work/all"; then echo "ok    $1: fails with $2 doing nothing"
  else echo "FAIL  $1: did not end in a definitive failure for $2"; tail -5 "$work/out"; status=1; fi
}

check uart_tx        uart_tx              's/on tx_nonempty -> START/on never -> START/'
check uart_rx        uart_rx              's/on in_low -> START/on never -> START/'
check spi_master     spi_master_mode0     's/on tx_nonempty -> ASSERT/on never -> ASSERT/'
check spi_peripheral spi_peripheral_mode0 's/on tx_nonempty -> LOAD;  on in2_high -> EMPTY/on never -> LOAD;  on never -> EMPTY/'
check spi_modes      spi_master_mode1     's/on tx_nonempty -> ASSERT/on never -> ASSERT/'
check spi_modes      spi_master_mode2     's/on tx_nonempty -> ASSERT/on never -> ASSERT/'
check spi_modes      spi_master_mode3     's/on tx_nonempty -> ASSERT/on never -> ASSERT/'
check spi_modes      spi_peripheral_mode1 's/on tx_nonempty -> LOAD;  on in2_high -> FIRST/on never -> LOAD;  on never -> FIRST/'
check spi_modes      spi_peripheral_mode2 's/on tx_nonempty -> LOAD;  on in2_low -> EMPTY/on never -> LOAD;  on never -> EMPTY/'
check spi_modes      spi_peripheral_mode3 's/on tx_nonempty -> LOAD;  on in2_low -> FIRST/on never -> LOAD;  on never -> FIRST/'
check i2c_master     i2c_master_write1    's/on tx_nonempty -> STARTC/on never -> STARTC/'
check i2c_arb        i2c_master_arb       's/on tx_nonempty -> STARTC/on never -> STARTC/'
check i2c_full       i2c_master           's/on tx_nonempty -> CMD/on never -> CMD/g'
check can_rx         can_frame_rx_var     's/on in_low -> HALF/on never -> HALF/'
check can_rx_ack     can_frame_rx_ack     's/on in_low -> HALF/on never -> HALF/'
check can_tx         can_frame_tx         's/on tx_nonempty -> LEN/on never -> LEN/'
check usb_rx         usb_ls_token_rx      's/on in_low -> HALF/on never -> HALF/'
check usb_rx         usb_ls_token_rx_eop  's/on in2_high -> HALF/on never -> HALF/'
check usb_token      usb_ls_token_tx      's/on tx_nonempty -> PULL/on never -> PULL/'
check hc595          hc595_tx             's/on tx_nonempty -> LEN/on never -> LEN/'
check ws2812         ws2812_tx            's/on tx_nonempty -> LOAD/on never -> LOAD/'
check ws2812         sk6812_tx            's/on tx_nonempty -> LOAD/on never -> LOAD/'
check servo          servo_tx             's/on tx_nonempty -> LOAD/on never -> LOAD/'
check lin_tx         lin_tx               's/on tx_nonempty -> CMD/on never -> CMD/'
check dmx_tx         dmx_tx               's/on tx_nonempty -> CMD/on never -> CMD/'
check swd            swd_master           's/on tx_nonempty -> CMD/on never -> CMD/'
check i2c_target     i2c_target           's/on in_high -> IH;  else -> IDLE/on never -> IH;  else -> IDLE/'
check i2s_rx         i2s_rx               '/state START/,/}/s/else -> AL/on never -> AL;  else -> START/'
check servo_rx       servo_rx             's/on in_low -> LOW;/on never -> LOW;/'
check nec_rx         nec_rx               's/on in_low -> LEADM/on never -> LEADM/'
check dht_rx         dht_rx               's/on tx_nonempty -> START/on never -> START/'
check hc165          hc165_rx             's/on tx_nonempty -> PULL/on never -> PULL/'
check i2s_tx         i2s_tx               's/on tx_nonempty -> START;  else -> IDLE/on never -> START;  else -> IDLE/'
check onewire        onewire_master       's/on tx_nonempty -> CMD/on never -> CMD/'
check ps2_rx         ps2_rx               's/on in2_low -> START/on never -> START/'
check uart_tx_frames uart_tx_parity       's/on tx_nonempty -> START/on never -> START/'
check uart_tx_frames uart_tx_2stop        's/on tx_nonempty -> START/on never -> START/'
check uart_rx_parity uart_rx_parity       's/on in_low -> START/on never -> START/'
check spi_long       spi_master_long_mode0 's/on tx_nonempty -> CMD/on never -> CMD/g'
check spi_long       spi_master_long_mode1 's/on tx_nonempty -> CMD/on never -> CMD/g'
check spi_long       spi_master_long_mode2 's/on tx_nonempty -> CMD/on never -> CMD/g'
check spi_long       spi_master_long_mode3 's/on tx_nonempty -> CMD/on never -> CMD/g'
check ps2_tx         ps2_tx               's/on tx_nonempty -> HOLD/on never -> HOLD/'
rm -rf "$work"
exit $status
