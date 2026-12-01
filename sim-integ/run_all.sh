#!/bin/sh
# integration regression : seeds x configurations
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
run small_buffers  "-DFIFO_AW=3 -DRX_AW=1 -DDUMMY=4" 4
run dummy1         "-DDUMMY=1" 5
run dummy20_bigbuf "-DDUMMY=20 -DFIFO_AW=8 -DRX_AW=6" 6
run board_9ns      "-DBD_CLK=4.0 -DBD_DAT=5.0" 7
run board_13ns_div2 "-DBD_CLK=6.0 -DBD_DAT=7.0 -DDIV_MIN=2" 8
run board_17ns     "-DBD_CLK=8.0 -DBD_DAT=9.0" 9
# negative test : data faster than the clock (command hold violated at the slave)
if PARAMS="-DBD_CLK=2.0 -DBD_DAT=1.0" ./run.sh 10 > log_hold_violation_s10.txt 2>&1; then
  fail=$((fail+1)); echo "FAIL  hold_violation seed=10  (expected errors, but it passed)"
else
  pass=$((pass+1)); echo "PASS  hold_violation seed=10  (failed as expected: $(grep -c ERROR log_hold_violation_s10.txt) errors)"
fi
echo "----"; echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
