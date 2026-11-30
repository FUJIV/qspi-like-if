#!/bin/sh
# master unit regression : seeds x RX FIFO depth
cd "$(dirname "$0")"
pass=0; fail=0
run() {   # $1 = label, $2 = PARAMS, $3 = seed
  if PARAMS="$2" ./run.sh "$3" > "log_$1_s$3.txt" 2>&1; then
    pass=$((pass+1)); echo "PASS  $1 seed=$3"
  else
    fail=$((fail+1)); echo "FAIL  $1 seed=$3  (see log_$1_s$3.txt)"
  fi
}
for s in 1 2 3; do run default "" $s; done
run rx_aw1 "-DRX_AW=1" 4
run rx_aw8 "-DRX_AW=8" 5
echo "----"; echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
