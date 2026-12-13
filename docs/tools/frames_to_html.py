#!/usr/bin/env python3
"""Turn frames recorded with  arcade/video4/play.sh -rec <file>  into HTML <pre> blocks.

The bytes shown on the page are exactly what the FPGAs sent (ANSI/UTF-8); only the
escape codes are translated to <span> styles. One frame per game is chosen:
Snake = longest snake, Lights Out = any, Tic-Tac-Toe = most marks, Mastermind = most rows.

  python3 docs/tools/frames_to_html.py video4-stress.rec docs/index.html

The blocks are written between <!--FRAME:name--> and <!--/FRAME:name--> markers in the page.
"""
import html
import re
import sys


def load(path):
    d = open(path, 'rb').read()
    out, i = [], 0
    while i < len(d):
        nl = d.index(b'\n', i)
        parts = d[i:nl].split()
        i = nl + 1
        if parts[0] == b'F':
            n = int(parts[2])
            out.append(d[i:i + n])
            i += n
    return out


def xterm(n):
    base = ['000000', '800000', '008000', '808000', '000080', '800080', '008080', 'c0c0c0',
            '808080', 'ff0000', '00ff00', 'ffff00', '0000ff', 'ff00ff', '00ffff', 'ffffff']
    if n < 16:
        return '#' + base[n]
    if n < 232:
        n -= 16
        lv = [0, 95, 135, 175, 215, 255]
        return '#%02x%02x%02x' % (lv[n // 36], lv[n // 6 % 6], lv[n % 6])
    g = 8 + 10 * (n - 232)
    return '#%02x%02x%02x' % (g, g, g)


def to_html(frame):
    s = frame.decode('utf-8')
    st = {'fg': None, 'b': False, 'dim': False, 'u': False, 'inv': False}
    out, buf = [], []

    def flush():
        if not buf:
            return
        text = html.escape(''.join(buf))
        buf.clear()
        css = []
        fg = st['fg'] or '#cccccc'
        if st['inv']:
            css += ['background:' + fg, 'color:#0c0c0c']
        else:
            css.append('color:' + fg)
        if st['b']:
            css.append('font-weight:bold')
        if st['dim']:
            css.append('opacity:0.6')
        if st['u']:
            css.append('text-decoration:underline')
        out.append('<span style="%s">%s</span>' % (';'.join(css), text))

    for tok in re.split(r'(\x1b\[[0-9;?]*[A-Za-z])', s):
        if not tok:
            continue
        if tok.startswith('\x1b['):
            if tok[-1] != 'm':
                continue                      # ESC[H, ESC[K, ESC[J: positioning only
            flush()
            ps = [int(p) for p in tok[2:-1].split(';') if p != ''] or [0]
            k = 0
            while k < len(ps):
                p = ps[k]
                if p == 0:
                    st.update(fg=None, b=False, dim=False, u=False, inv=False)
                elif p == 1:
                    st['b'] = True
                elif p == 2:
                    st['dim'] = True
                elif p == 4:
                    st['u'] = True
                elif p == 7:
                    st['inv'] = True
                elif p == 38 and k + 2 < len(ps) and ps[k + 1] == 5:
                    st['fg'] = xterm(ps[k + 2])
                    k += 2
                k += 1
        else:
            buf.append(tok.replace('\r', ''))
    flush()
    body = ''.join(out).strip('\n')
    return '<pre class="term">' + body + '</pre>'


def game(f):
    m = re.search(rb'\x1b\[1;7;38;5;\d+m F(\d) ', f)
    return int(m.group(1)) - 1 if m else -1


def plain(f):
    return re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', f.decode('utf-8'))


def pick(frames):
    by = {0: [], 1: [], 2: [], 3: []}
    for f in frames:
        if f.startswith(b'\x1b[H') and f.endswith(b'\x1b[J') and game(f) in by:
            by[game(f)].append(f)
    def snake_len(f):
        m = re.search(r'Length: (\d+)', plain(f))
        return int(m.group(1)) if m else 0
    def ttt_marks(f):
        p = plain(f)
        return sum(line.count(' X ') + line.count(' O ') for line in p.split('\n') if '┃' in line)
    def mm_rows(f):
        return sum(1 for line in plain(f).split('\n') if re.match(r' {3,4}\d+  ', line) and '·' not in line)
    return {
        'snake': max(by[0], key=snake_len),
        'lights': by[1][len(by[1]) // 2],
        'ttt': max(by[2], key=ttt_marks),
        'mastermind': max(by[3], key=mm_rows),
    }


if __name__ == '__main__':
    frames = load(sys.argv[1])
    page = open(sys.argv[2], encoding='utf-8').read()
    for name, f in pick(frames).items():
        block = to_html(f)
        a, b = '<!--FRAME:%s-->' % name, '<!--/FRAME:%s-->' % name
        if a in page:
            i, j = page.index(a) + len(a), page.index(b)
            page = page[:i] + block + page[j:]
            print('%-10s %5d bytes from the FPGA' % (name, len(f)))
    open(sys.argv[2], 'w', encoding='utf-8').write(page)
