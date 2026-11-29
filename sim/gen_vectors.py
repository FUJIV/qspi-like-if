#!/usr/bin/env python3
"""Generate AXIS input vectors and expected QSPI output (data + CRC-32)."""
import random
import sys
import zlib

seed = int(sys.argv[1]) if len(sys.argv) > 1 else 1
random.seed(seed)

lengths = [random.randint(1, 24) for _ in range(30)]
lengths.insert(10, 100)   # longer than the 64-word buffer -> backpressure
lengths.insert(0, 1)

vec, exp = [], []
for n in lengths:
    words = [random.getrandbits(32) for _ in range(n)]
    for i, w in enumerate(words):
        last = 1 if i == n - 1 else 0
        vec.append((last << 32) | w)
    exp.extend(words)
    data = b"".join(w.to_bytes(4, "big") for w in words)  # [31:24] first
    exp.append(zlib.crc32(data) & 0xFFFFFFFF)

with open("in.hex", "w") as f:
    for v in vec:
        f.write(f"{v:09x}\n")
with open("expected.txt", "w") as f:
    for w in exp:
        f.write(f"{w:08x}\n")
with open("vec_cfg.vh", "w") as f:
    f.write(f"`define NVEC {len(vec)}\n`define NEXP {len(exp)}\n")

print(f"seed={seed} packets={len(lengths)} in_words={len(vec)} exp_words={len(exp)}")
