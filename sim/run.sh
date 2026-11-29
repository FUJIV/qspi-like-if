#!/bin/sh
# usage : ./run.sh [seed] [dump]
#   env : PARAMS="-DFIFO_AW=2 -DDUMMY=1 -DSCLK_HALF=50.0"   (optional)
#   dump: writes tb.vcd (or set DUMPFILE=name.vcd)
set -e
cd "$(dirname "$0")"
SEED=${1:-1}
PLUS=""
if [ "$2" = "dump" ]; then PLUS="+dump +dumpfile=${DUMPFILE:-tb.vcd}"; fi
python3 gen_vectors.py "$SEED"
iverilog -g2005 -Wall -o tb.vvp -I . -I ../rtl $PARAMS tb_qspi_rsp.v ../rtl/*.v 2>&1 | grep -v "timescale" | grep -v "inherited timescale" || true
vvp -n tb.vvp $PLUS | tee sim.log
grep -q "tb_errors=0" sim.log
python3 check.py
