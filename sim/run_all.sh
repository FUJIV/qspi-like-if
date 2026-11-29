#!/bin/sh
# regression : seeds x parameter configurations
cd "$(dirname "$0")"
pass=0; fail=0
run() {   # $1 = label, $2 = PARAMS, $3 = seed
  if PARAMS="$2" ./run.sh "$3" > "log_$1_s$3.txt" 2>&1; then
    pass=$((pass+1)); echo "PASS  $1 seed=$3"
  else
    fail=$((fail+1)); echo "FAIL  $1 seed=$3  (see log_$1_s$3.txt)"
  fi
}
for s in 1 2 3 4 5 6; do run default "" $s; done
for s in 1 2;         do run aw2_dummy1 "-DFIFO_AW=2 -DDUMMY=1" $s; done
for s in 3 4;         do run aw3_dummy4 "-DFIFO_AW=3 -DDUMMY=4" $s; done
for s in 5;           do run aw8_dummy20 "-DFIFO_AW=8 -DDUMMY=20" $s; done
for s in 6;           do run sclk10mhz "-DSCLK_HALF=50.0" $s; done
for s in 7;           do run sclk36mhz "-DSCLK_HALF=13.7" $s; done
echo "----"; echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
