#!/usr/bin/env python3
"""Analyse or replay a recording made with  ./play.sh -rec <file>.

  ./replay.py <file>              statistics: frame gaps, bursts, what happened around each '!' mark
  ./replay.py <file> --play 0.1   replay in the terminal at 0.1x speed (any factor; q/Ctrl+C stops)

Record format: "F <ms> <len>\\n" + frame bytes (received), "S <ms>" (an older frame was skipped),
"D <ms>" (a frame was drawn), "M <ms>" ('!' pressed: glitch marker).
"""
import sys, time


def load(path):
    d = open(path, 'rb').read()
    ev, i = [], 0
    while i < len(d):
        nl = d.index(b'\n', i)
        parts = d[i:nl].split()
        kind, t = parts[0].decode(), int(parts[1])
        i = nl + 1
        if kind == 'F':
            n = int(parts[2])
            ev.append(('F', t, d[i:i + n]))
            i += n
        else:
            ev.append((kind, t, None))
    return ev


def stats(ev):
    fr = [e for e in ev if e[0] == 'F']
    print(f"frames received: {len(fr)}   drawn: {sum(e[0]=='D' for e in ev)}   "
          f"skipped (stale): {sum(e[0]=='S' for e in ev)}   dropped (damaged): {sum(e[0]=='X' for e in ev)}   marks: {sum(e[0]=='M' for e in ev)}")
    gaps = [b[1] - a[1] for a, b in zip(fr, fr[1:])]
    if gaps:
        print(f"gap between frames: min {min(gaps)} ms, max {max(gaps)} ms, "
              f"<5 ms (burst) {sum(g < 5 for g in gaps)}x, >300 ms {sum(g > 300 for g in gaps)}x")
    bad = [k for k, e in enumerate(fr) if not (e[2].startswith(b'\x1b[H') and e[2].endswith(b'\x1b[J'))]
    print(f"malformed frames: {len(bad)}")
    for e in ev:
        if e[0] == 'M':
            t = e[1]
            near = [x for x in ev if t - 1500 <= x[1] <= t and x[0] != 'M']
            print(f"\nmark at {t} ms. Events in the 1.5 s before it:")
            for x in near:
                print(f"   {x[1]:>7} ms  {x[0]}" + (f"  {len(x[2])} bytes" if x[0] == 'F' else ""))


def play(ev, speed):
    out = sys.stdout.buffer
    out.write(b'\x1b[?1049h\x1b[2J\x1b[?25l')
    try:
        prev = None
        for e in ev:
            if e[0] not in ('D', 'M', 'F'):
                continue
            if prev is not None:
                time.sleep(max(0, (e[1] - prev) / 1000.0 / speed))
            prev = e[1]
            if e[0] == 'F':
                last = e[2]
            elif e[0] == 'D':
                out.write(last)
                out.flush()
            elif e[0] == 'M':
                out.write(b'\x1b[1;1H\x1b[41;97m  <-- you pressed ! here  \x1b[0m')
                out.flush()
                time.sleep(1.5)
    except KeyboardInterrupt:
        pass
    finally:
        out.write(b'\x1b[0m\x1b[?25h\x1b[?1049l')
        out.flush()


if __name__ == '__main__':
    events = load(sys.argv[1])
    if '--play' in sys.argv:
        play(events, float(sys.argv[sys.argv.index('--play') + 1]))
    else:
        stats(events)
