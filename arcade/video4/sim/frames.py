#!/usr/bin/env python3
"""Split a tb_video4 out.txt dump into frames and show them as plain text (ANSI stripped).
   frames.py out.txt [--all] [--raw N]"""
import re, sys
toks = open(sys.argv[1]).read().split()
buf, frames, events = bytearray(), [], []
for t in toks:
    if t == 'P':
        continue
    if t[0] in 'CK':
        events.append((len(frames), t)); continue
    buf.append(int(t))
data = bytes(buf)
parts = data.split(b'\x1b[J')
trimmed = 0
for i, f in enumerate(parts[:-1]):
    k = f.rfind(b'\x1b[H')
    if k > 0:
        trimmed += 1          # rest of a frame cut off by a deselect: the host does the same
        f = f[k:]
    frames.append(f + b'\x1b[J')
print(f"{len(data)} bytes, {len(frames)} frames, trailing {len(parts[-1])} bytes, events {events}")
bad = [i for i, f in enumerate(frames) if not f.startswith(b'\x1b[H') or f.count(b'\x1b[H') != 1]
print("trimmed (partial frame before a deselect):", trimmed)
print("frames not starting with exactly one ESC[H:", bad)
try:
    for f in frames: f.decode('utf-8')
    print("all frames valid UTF-8")
except UnicodeDecodeError as e:
    print("UTF-8 ERROR", e)
def plain(f):
    s = f.decode('utf-8', 'replace')
    if '--colour' in sys.argv:
        s = re.sub(r'\x1b\[(?:1;)?(?:7;)?38;5;(\d+)m', lambda m: '{' + m.group(1) + '}', s)
    s = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', s)
    return s.replace('\r', '')
sel = range(len(frames)) if '--all' in sys.argv else [len(frames) - 1]
if '--raw' in sys.argv:
    print(repr(frames[int(sys.argv[sys.argv.index('--raw') + 1])]))
for i in sel:
    print(f"----- frame {i} ({len(frames[i])} bytes)")
    print(plain(frames[i]))
