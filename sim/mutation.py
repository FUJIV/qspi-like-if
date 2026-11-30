#!/usr/bin/env python3
"""Mutation test: inject known bugs into a copy of the RTL and check that the
testbench FAILS on every one of them.

usage: python3 mutation.py [seed]      (run from sim/, takes a few minutes)
"""
import os
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
RTL = os.path.join(HERE, "..", "rtl")

# (id, description, file, old, new)
MUTANTS = [
    ("M1", "pop immediately at load (no deferred pop)", "qspi_tx.v",
     "assign fifo_pop = pop_pending;", "assign fifo_pop = take & ~fifo_empty;"),
    ("M2", "dummy one cycle short", "qspi_cmd_ctrl.v",
     "DUMMY_LAST = DUMMY_CYCLES - 1", "DUMMY_LAST = DUMMY_CYCLES - 2"),
    ("M3", "CRC without final XOR", "axis_crc32_append.v",
     "s_axis_tdata : ~crc", "s_axis_tdata : crc"),
    ("M4", "unknown command goes to DUMMY", "qspi_cmd_ctrl.v",
     "ST_IGNORE : ST_DUMMY", "ST_DUMMY : ST_DUMMY"),
    ("M5", "OE on all lanes", "qspi_tx.v",
     "io_oe_p <= lane_oe(mode);", "io_oe_p <= 4'b1111;"),
    ("M6", "TREADY not gated by reset", "axis_crc32_append.v",
     "assign s_axis_tready = rst_n & ", "assign s_axis_tready = "),
    ("M7", "CS# does not reset the SCLK domain", "qspi_slave_core.v",
     "wire       arst = cs_n | ~rst_n;", "wire       arst = ~rst_n;"),
    ("M8", "CRC written while FIFO full", "axis_crc32_append.v",
     "wire crc_fire = (state == ST_CRC) & ~fifo_full;", "wire crc_fire = (state == ST_CRC);"),
    ("M9", "pop_pending not cleared by CS#", "qspi_tx.v",
     "  // pop_pending\n  always @(posedge sclk or posedge arst) begin\n    if (arst) begin",
     "  // pop_pending\n  always @(posedge sclk) begin\n    if (1'b0) begin"),
    ("M10", "underflow also requests a pop", "qspi_tx.v",
     "pop_pending <= take & ~fifo_empty;", "pop_pending <= take;"),
    ("M11", "CRC register keeps its value across reset", "axis_crc32_append.v",
     "      crc <= CRC_INIT;\n    end else if (in_fire)",
     "      crc <= (^crc === 1'bx) ? CRC_INIT : crc;\n    end else if (in_fire)"),
    ("M12", "pad OE not cleared by CS#", "qspi_tx.v",
     "  // io_oe (IOB, falling edge)\n  always @(negedge sclk or posedge arst) begin\n    if (arst) begin",
     "  // io_oe (IOB, falling edge)\n  always @(negedge sclk) begin\n    if (1'b0) begin"),
    ("M13", "empty ignored at load (no underflow word)", "qspi_tx.v",
     "wire [31:0] word  = fifo_empty ? UNDERFLOW_WORD : fifo_rdata;",
     "wire [31:0] word  = fifo_rdata;"),
    ("M14", "FIFO full flag one word late", "async_fifo.v",
     "wfull <= wfull_next;", "wfull <= wfull_next & wfull;"),
    ("M15", "pads follow the rising-edge stage directly (old edge-aligned design)", "qspi_tx.v",
     None, None),  # special: bypass both falling-edge registers
    ("M16", "OE follows the rising-edge stage (drives half a cycle early)", "qspi_tx.v",
     "  // io_oe (IOB, falling edge)\n  always @(negedge sclk or posedge arst) begin\n    if (arst) begin\n      io_oe <= 4'b0000;\n    end else begin\n      io_oe <= io_oe_p;\n    end\n  end",
     "  always @(*) io_oe = io_oe_p;"),
    ("M17", "data follows the rising-edge stage (changes on rising edge)", "qspi_tx.v",
     "  // io_o (IOB, falling edge)\n  always @(negedge sclk or posedge arst) begin\n    if (arst) begin\n      io_o <= 4'b0000;\n    end else begin\n      io_o <= io_o_p;\n    end\n  end",
     "  always @(*) io_o = io_o_p;"),
]


def run(cmd, cwd):
    return subprocess.run(cmd, cwd=cwd, shell=True, capture_output=True, text=True)


def main():
    seed = sys.argv[1] if len(sys.argv) > 1 else "1"
    work = tempfile.mkdtemp(prefix="qspi_mut_")
    for f in ("tb_qspi_rsp.v", "gen_vectors.py", "check.py"):
        shutil.copy(os.path.join(HERE, f), work)
    run(f"python3 gen_vectors.py {seed}", work)

    survived = 0
    for mid, desc, fname, old, new in MUTANTS:
        rtl = os.path.join(work, "rtl")
        shutil.rmtree(rtl, ignore_errors=True)
        shutil.copytree(RTL, rtl)
        path = os.path.join(rtl, fname)
        src = open(path).read()
        if mid == "M15":
            pats = [(m[3], m[4]) for m in MUTANTS if m[0] in ("M16", "M17")]
            if not all(a in src for a, _ in pats):
                print(f"{mid}: pattern not found"); survived += 1; continue
            for a, b in pats:
                src = src.replace(a, b, 1)
        else:
            if old not in src:
                print(f"{mid}: pattern not found -> mutation list is stale"); survived += 1; continue
            src = src.replace(old, new, 1)
        open(path, "w").write(src)

        c = run("iverilog -g2005 -o m.vvp -I . -I rtl tb_qspi_rsp.v rtl/*.v", work)
        if c.returncode != 0:
            print(f"{mid}: compile error (counts as killed) | {desc}")
            continue
        r = run("timeout 600 vvp -n m.vvp", work)
        out = r.stdout
        tb_ok = "tb_errors=0" in out
        chk = run("python3 check.py", work)
        killed = (not tb_ok) or chk.returncode != 0
        first = next((l.strip() for l in out.splitlines() if "ERROR" in l), "")
        status = "KILLED " if killed else "SURVIVED"
        if not killed:
            survived += 1
        print(f"{mid:4s} {status} | {desc} | {first[:90]}")

    shutil.rmtree(work, ignore_errors=True)
    print("----")
    print(f"mutants={len(MUTANTS)} survived={survived}")
    sys.exit(1 if survived else 0)


if __name__ == "__main__":
    main()
