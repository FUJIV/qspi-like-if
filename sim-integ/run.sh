#!/bin/sh
# integration test : qspi_rd_master <-> qspi_rsp
# usage : ./run.sh [seed] [dump]
#   env : PARAMS="-DFIFO_AW=3 -DDUMMY=4 -DRX_AW=1 -DBD_CLK=4.0 -DBD_DAT=5.0 -DDIV_MIN=2"
set -e
cd "$(dirname "$0")"
SEED=${1:-1}
PLUS=""
if [ "$2" = "dump" ]; then PLUS="+dump +dumpfile=${DUMPFILE:-tb_integ.vcd}"; fi
iverilog -g2005 -Wall -o tb.vvp -DSEED=$SEED -I ../rtl $PARAMS tb_integ.v ../rtl/*.v ../src-master/*.v 2>&1 | grep -v "timescale" || true
vvp -n tb.vvp $PLUS | tee sim.log
grep -q "tb_errors=0" sim.log
echo PASS
