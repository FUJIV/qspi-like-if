#!/usr/bin/env python3
"""Mutation test for the QSPI read master: inject known bugs into a copy of
src-master and check that the unit testbench FAILS on every one of them.

usage: python3 mutation.py [seed]      (run from sim-master/)
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "src-master")

# (id, description, file, old, new)
MUTANTS = [
    ("MM1", "sample delay ignored", "qspim_rx.v",
     "wire cap = (l_sdly == 4'd0) ? samp_req : rq[l_sdly - 4'd1];", "wire cap = samp_req;"),
    ("MM2", "IO0 released one cycle late", "qspim_seq.v",
     "end else if (enter_high & (cyc >= 24'd8)) begin", "end else if (enter_high & (cyc >= 24'd9)) begin"),
    ("MM3", "no SCLK stretching (RX overflow possible)", "qspim_seq.v",
     "wire        stall     = data_edge & ~rx_room;", "wire        stall     = 1'b0;"),
    ("MM4", "CRC compared without final inversion", "qspim_rx.v",
     "wire        crc_bad   = (wnew != ~crc);", "wire        crc_bad   = (wnew != crc);"),
    ("MM5", "TLAST never set", "qspim_rx.v",
     "assign wdata       = {is_crc & crc_bad, is_crc, pend};", "assign wdata       = {is_crc & crc_bad, 1'b0, pend};"),
    ("MM6", "SCLK idle level does not track CPOL", "qspim_seq.v",
     "end else if (go | (ns == ST_IDLE)) begin", "end else if (go) begin"),
    ("MM7", "command bit order wrong", "qspim_seq.v",
     "io0_o <= l_opcode[3'd7 - cyc[2:0]];", "io0_o <= l_opcode[cyc[2:0]];"),
    ("MM8", "one SCLK cycle missing", "qspim_seq.v",
     "wire [23:0] total_cfg = 24'd8 + {16'd0, cfg_dummy}", "wire [23:0] total_cfg = 24'd7 + {16'd0, cfg_dummy}"),
    ("MM9", "CS# high time not enforced", "qspim_seq.v",
     "      ST_GAP:  if (phase_end)            ns = ST_IDLE;", "      ST_GAP:                            ns = ST_IDLE;"),
    ("MM10", "STATUS W1C does not clear DONE", "qspim_axil_regs.v",
     "end else if (wr_status & s_axil_wdata[1]) begin", "end else if (1'b0) begin"),
    ("MM11", "IO0 updated on the falling edge (old center-aligned design)", "qspim_seq.v",
     "end else if (enter_high & (cyc <= 24'd7)) begin", "end else if (enter_low & (cyc <= 24'd7)) begin"),
    ("MM12", "dual lanes swapped", "qspim_rx.v",
     "2'd2:    shift_in = {sr[29:0], lanes[1:0]};", "2'd2:    shift_in = {sr[29:0], lanes[0], lanes[1]};"),
    # note: loosening rx_room to ">= 1 free word" is an EQUIVALENT mutant (the pending
    # write always lands before the next sampling edge is checked), so it is not listed.
    ("MM13", "SCLK forced low during CS# setup/hold (mode 3 breaks)", "qspim_seq.v",
     "    end else begin\n      sclk <= l_cpol;\n    end", "    end else begin\n      sclk <= 1'b0;\n    end"),
    ("MM14", "CS# setup phase skipped", "qspim_seq.v",
     "      ST_CSS:  if (phase_end)            ns = ST_LOW;", "      ST_CSS:                            ns = ST_LOW;"),
    ("MM15", "CRC word forwarded as data (pending logic off)", "qspim_rx.v",
     "assign wr_en       = word_done & pend_v;", "assign wr_en       = word_done;"),
    ("MM16", "sample one aclk cycle late when SDLY=0", "qspim_rx.v",
     "wire cap = (l_sdly == 4'd0) ? samp_req : rq[l_sdly - 4'd1];", "wire cap = rq[l_sdly];"),
    ("MM17", "IO0 released on the falling edge after bit 0", "qspim_seq.v",
     "end else if (enter_high & (cyc >= 24'd8)) begin", "end else if (enter_low & (cyc >= 24'd8)) begin"),
]


def run(cmd, cwd):
    return subprocess.run(cmd, cwd=cwd, shell=True, capture_output=True, text=True)


def main():
    seed = sys.argv[1] if len(sys.argv) > 1 else "1"
    work = tempfile.mkdtemp(prefix="qspim_mut_")
    shutil.copy(os.path.join(HERE, "tb_qspi_rd_master.v"), work)
    survived = 0
    for mid, desc, fname, old, new in MUTANTS:
        src = os.path.join(work, "src")
        shutil.rmtree(src, ignore_errors=True)
        shutil.copytree(SRC, src)
        path = os.path.join(src, fname)
        text = open(path).read()
        if old not in text:
            print(f"{mid}: pattern not found -> mutation list is stale"); survived += 1; continue
        open(path, "w").write(text.replace(old, new, 1))
        c = run(f"iverilog -g2005 -DSEED={seed} -o m.vvp tb_qspi_rd_master.v src/*.v", work)
        if c.returncode != 0:
            print(f"{mid:5s} KILLED  | {desc} | compile error"); continue
        r = run("timeout 900 vvp -n m.vvp", work)
        killed = "tb_errors=0" not in r.stdout
        first = next((l.strip() for l in r.stdout.splitlines() if "ERROR" in l), "")
        if not killed:
            survived += 1
        print(f"{mid:5s} {'KILLED ' if killed else 'SURVIVED'} | {desc} | {first[:95]}")
    shutil.rmtree(work, ignore_errors=True)
    print("----")
    print(f"mutants={len(MUTANTS)} survived={survived}")
    sys.exit(1 if survived else 0)


if __name__ == "__main__":
    main()
