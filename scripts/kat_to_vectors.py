#!/usr/bin/env python3
"""Convert the official Ascon-AEAD128 KAT file (LWC format) into a fixed-width
vector file for the Verilog testbench. Fields are hex, byte 0 first; AD, PT and
CT are left-aligned in 32-byte fields (the KAT covers lengths 0..32).

line: adlen ptlen key nonce ad pt ct tag
"""
import sys

def field(h, n=32):
    return (h + "00" * n)[: 2 * n]

src, dst = sys.argv[1], sys.argv[2]
vecs, cur = [], {}
for line in open(src):
    line = line.strip()
    if not line:
        if cur:
            vecs.append(cur); cur = {}
        continue
    k, _, v = line.partition("=")
    cur[k.strip()] = v.strip()
if cur:
    vecs.append(cur)

with open(dst, "w") as f:
    for v in vecs:
        pt, ad, ctt = v["PT"], v["AD"], v["CT"]
        ct, tag = ctt[: len(pt)], ctt[len(pt):]
        assert len(tag) == 32
        f.write(f"{len(ad)//2} {len(pt)//2} {v['Key']} {v['Nonce']} {field(ad)} {field(pt)} {field(ct)} {tag}\n")
print(f"{len(vecs)} vectors -> {dst}")
