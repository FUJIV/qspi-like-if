#!/usr/bin/env python3
"""Compare QSPI read log (out.txt) with expected.txt. 'DROP' = partially read word (discarded)."""
import sys

exp = [int(l, 16) for l in open("expected.txt") if l.strip()]
out = [l.strip() for l in open("out.txt") if l.strip()]

p, errors, drops = 0, 0, 0
for line in out:
    if line == "DROP":
        p += 1
        drops += 1
        continue
    got = int(line, 16)
    if p >= len(exp):
        print(f"ERROR: extra word {got:08x}")
        errors += 1
        continue
    if got != exp[p]:
        print(f"ERROR: idx {p}: got {got:08x} exp {exp[p]:08x}")
        errors += 1
    p += 1

if p != len(exp):
    print(f"ERROR: consumed {p} of {len(exp)} expected words")
    errors += 1

print(f"compared={len(out) - drops} dropped={drops} errors={errors}")
print("PASS" if errors == 0 else "FAIL")
sys.exit(1 if errors else 0)
