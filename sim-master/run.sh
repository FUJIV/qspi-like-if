#!/bin/sh
# master unit test
# usage : ./run.sh [seed] [dump]
#   env : PARAMS="-DRX_AW=2"   (optional)
set -e
cd "$(dirname "$0")"
SEED=${1:-1}
PLUS=""
if [ "$2" = "dump" ]; then PLUS="+dump +dumpfile=${DUMPFILE:-tb_master.vcd}"; fi
iverilog -g2005 -Wall -o tb.vvp -DSEED=$SEED $PARAMS tb_qspi_rd_master.v ../src-master/*.v 2>&1 | grep -v "timescale" || true
vvp -n tb.vvp $PLUS | tee sim.log
grep -q "tb_errors=0" sim.log
echo PASS
