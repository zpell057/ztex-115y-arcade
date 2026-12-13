// Host for the 4-game FPGA-rendered arcade. It knows nothing about the games:
//   1. ZTEX's shipped ucecho firmware -> fast-configure all four FPGAs (one game each)
//   2. switch the FX2 to our streaming firmware (FPGAs keep their configuration)
//   3. copy frames from EP2 to the terminal, send keys with vendor command 0x61, and switch FPGAs
//      with selectFpga (the firmware resets the FIFO in between; the FPGA redraws 60 ms later)
//
//   ./play.sh                 play   (Tab / Shift-Tab / F1-F4 / Alt+1-4 switch, q quit)
//   ./play.sh -rec <file>     play and record every frame (analyse with ../video/replay.py)
//   ./play.sh -test           automated hardware test of all four games and of switching
//   ./play.sh -stress <s> [file]  random keys + switches for <s> seconds, checks every frame
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.*;
import java.util.concurrent.*;
import java.util.regex.*;
import ch.ntb.usb.*;
import ztex.*;

class Video4 extends Ztex1v1 {
    static final String[] BITS  = { "snake.bit", "lights.bit", "ttt.bit", "mastermind.bit" };
    static final String[] NAMES = { "Snake", "Lights Out", "Tic-Tac-Toe", "Mastermind" };
    static final int MUTE_MS = 40;      // after a switch, ignore input this long (the new FPGA waits 60 ms)

    Video4(ZtexDevice1 d) throws UsbException { super(d); }

    // ---------------------------------------------------------------- stream state
    final LinkedBlockingQueue<byte[]> q = new LinkedBlockingQueue<>();
    final byte[] acc = new byte[1 << 16];
    int alen = 0;
    int cur = 0, toggle = 0;
    long t0, muteUntil = 0;
    long bytes = 0, reads = 0, framesIn = 0, trimmed = 0, dropped = 0, switches = 0;
    OutputStream rec = null;

    static class Frame {
        final byte[] raw; final long t; final String s;
        Frame(byte[] raw, long t) { this.raw = raw; this.t = t; this.s = new String(raw, StandardCharsets.UTF_8); }
        // which game's tab is highlighted (0..3), or -1
        int game() {
            Matcher m = Pattern.compile("\033\\[1;7;38;5;\\d+m F(\\d) ").matcher(s);
            return m.find() ? m.group(1).charAt(0) - '1' : -1;
        }
        String plain() { return s.replaceAll("\033\\[[0-9;?]*[A-Za-z]", "").replace("\r", ""); }
    }

    long now() { return System.currentTimeMillis() - t0; }

    void startReader() {
        Thread reader = new Thread(() -> {
            // LONG timeout on purpose: short-timeout polling lost packets with libusb 0.1 over usbipd (see docs/index.html, section 8.3)
            byte[] b = new byte[512];
            while (true) {
                int r = LibusbJava.usb_bulk_read(handle(), 0x82, b, b.length, 60000);
                if (r > 0) q.add(Arrays.copyOf(b, r));
                else if (r != -110) {
                    try { Thread.sleep(10); } catch (InterruptedException e) { return; }
                }
            }
        });
        reader.setDaemon(true);
        reader.start();
    }

    // Wait up to waitMs for USB data; return the complete frames it finished (oldest first).
    List<Frame> poll(long waitMs) throws Exception {
        List<Frame> out = new ArrayList<>();
        byte[] chunk = q.poll(waitMs, TimeUnit.MILLISECONDS);
        while (chunk != null) {
            long t = now();
            bytes += chunk.length;
            reads++;
            if (t < muteUntil) {                                  // leftovers from the previous FPGA
                alen = 0;
                if (rec != null) rec.write(("Q " + t + " " + chunk.length + "\n").getBytes());
            } else {
                if (alen + chunk.length > acc.length) alen = 0;
                System.arraycopy(chunk, 0, acc, alen, chunk.length);
                alen += chunk.length;
                int start = 0;
                for (int i = 0; i + 2 < alen; i++) {
                    if (acc[i] == 27 && acc[i + 1] == '[' && acc[i + 2] == 'J') {
                        int s = start;
                        for (int j = i - 3; j >= start; j--)      // last ESC[H: drops a partial frame before it
                            if (acc[j] == 27 && acc[j + 1] == '[' && acc[j + 2] == 'H') { s = j; break; }
                        byte[] f = Arrays.copyOfRange(acc, start, i + 3);
                        if (rec != null) { rec.write(("F " + t + " " + f.length + "\n").getBytes()); rec.write(f); }
                        if (acc[s] == 27 && acc[s + 1] == '[' && acc[s + 2] == 'H') {
                            if (s != start) { trimmed++; if (rec != null) rec.write(("T " + t + "\n").getBytes()); }
                            framesIn++;
                            out.add(new Frame(Arrays.copyOfRange(acc, s, i + 3), t));
                        } else {
                            dropped++;
                            if (rec != null) rec.write(("X " + t + "\n").getBytes());
                        }
                        start = i + 3;
                        i += 2;
                    }
                }
                System.arraycopy(acc, start, acc, 0, alen - start);
                alen -= start;
            }
            chunk = q.poll();
        }
        return out;
    }

    void key(int k) throws Exception {
        toggle ^= 0x80;
        vendorCommand(0x61, "key", toggle | (k & 0x7f), 0);
    }

    void switchTo(int f) throws Exception {
        selectFpga(f);                     // firmware: deselect, reset FIFO, select
        cur = f;
        backlog.clear();
        switches++;
        muteUntil = now() + MUTE_MS;
        alen = 0;
        q.clear();
        if (rec != null) rec.write(("W " + now() + " " + f + "\n").getBytes());
    }

    // ---------------------------------------------------------------- keyboard
    static final int K_F1 = 1001, K_TAB = 9, K_BACKTAB = 1010;

    static int readKey() throws IOException {
        int c = System.in.read();
        if (c != 27) return c;
        try { Thread.sleep(15); } catch (InterruptedException e) { }
        if (System.in.available() == 0) return -2;               // lone Esc
        int b = System.in.read();
        if (b >= '1' && b <= '4') return K_F1 + (b - '1');        // Alt+1..4
        if (System.in.available() == 0) return -2;
        int k = System.in.read();
        if (b == 'O') {                                           // xterm: ESC O A / ESC O P
            if (k >= 'P' && k <= 'S') return K_F1 + (k - 'P');
        } else if (b == '[') {
            if (k == 'Z') return K_BACKTAB;
            if (k == '[' && System.in.available() > 0) {          // Linux console: ESC [ [ A
                int f = System.in.read();
                if (f >= 'A' && f <= 'D') return K_F1 + (f - 'A');
                return -2;
            }
            if (k >= '0' && k <= '9') {                           // ESC [ 1 1 ~ .. ESC [ 1 4 ~
                int n = k - '0', x;
                while (System.in.available() > 0 && (x = System.in.read()) != '~') {
                    if (x >= '0' && x <= '9') n = n * 10 + (x - '0'); else if (x == ';') break;
                }
                if (n >= 11 && n <= 14) return K_F1 + (n - 11);
                return -2;
            }
        }
        if (b == '[' || b == 'O') {                               // arrows -> w a s d
            if (k == 'A') return 'w';
            if (k == 'B') return 's';
            if (k == 'C') return 'd';
            if (k == 'D') return 'a';
        }
        return -2;
    }

    // ---------------------------------------------------------------- play
    void play() throws Exception {
        FileOutputStream term = new FileOutputStream(FileDescriptor.out);
        term.write("\033[?1049h\033[2J\033[?25l".getBytes());
        term.flush();
        try {
            Frame pending = null;
            long marks = 0;
            while (true) {
                List<Frame> fs = poll(pending != null ? 2 : 20);
                if (!fs.isEmpty()) {
                    if (pending != null && rec != null) rec.write(("S " + now() + "\n").getBytes());
                    pending = fs.get(fs.size() - 1);              // only the newest is worth drawing
                } else if (pending != null) {
                    term.write(pending.raw);
                    term.flush();
                    if (rec != null) { rec.write(("D " + now() + "\n").getBytes()); rec.flush(); }
                    pending = null;
                }
                while (System.in.available() > 0) {
                    int k = readKey();
                    if (k == 'q') return;
                    int to = -1;
                    if (k == K_TAB) to = (cur + 1) % 4;
                    else if (k == K_BACKTAB) to = (cur + 3) % 4;
                    else if (k >= K_F1 && k < K_F1 + 4) to = k - K_F1;
                    if (to >= 0) {
                        if (to != cur) {
                            switchTo(to);
                            pending = null;
                            term.write("\033[2J".getBytes());
                            term.flush();
                        }
                        continue;
                    }
                    if (k == '!') { marks++; if (rec != null) rec.write(("M " + now() + "\n").getBytes()); continue; }
                    if (k == 10) k = 13;
                    if (k == 8) k = 127;
                    if (k >= 1 && k <= 127) key(k);
                }
            }
        } finally {
            term.write("\033[0m\033[?25h\033[?1049l".getBytes());
            term.flush();
        }
    }

    // ---------------------------------------------------------------- automated test
    static final PrintStream out = new PrintStream(new FileOutputStream(FileDescriptor.out), true, StandardCharsets.UTF_8);
    int fails = 0, checks = 0;

    void check(String what, boolean ok) {
        checks++;
        out.println((ok ? "  ok    " : "  FAIL  ") + what);
        if (!ok) fails++;
    }

    // next frame (from the selected game) within ms, or null. poll() can finish several frames at
    // once; the extra ones wait in 'backlog' so none is skipped.
    final ArrayDeque<Frame> backlog = new ArrayDeque<>();
    Frame next(long ms) throws Exception {
        long end = now() + ms;
        while (true) {
            while (!backlog.isEmpty()) {
                Frame f = backlog.poll();
                if (f.game() != cur) { out.println("  FAIL  frame from game " + f.game() + " while " + cur + " is selected"); fails++; continue; }
                return f;
            }
            if (now() >= end) return null;
            backlog.addAll(poll(Math.max(1, Math.min(20, end - now()))));
        }
    }

    // send a key and return the frame it caused (the newest frame within ms after the first)
    Frame press(int k) throws Exception { return press(k, 400); }
    Frame press(int k, long ms) throws Exception {
        key(k);
        Frame f = next(ms);
        if (f == null) return null;
        Frame g;
        while ((g = next(30)) != null) f = g;
        return f;
    }

    // drain and return the newest frame within ms (null if none)
    Frame settle(long ms) throws Exception {
        Frame f = null, g;
        long end = now() + ms;
        while (now() < end && (g = next(end - now())) != null) f = g;
        return f;
    }

    Frame sw(int f) throws Exception {
        long t = now();
        switchTo(f);
        Frame fr = next(1000);
        check("switch to FPGA " + f + " (" + NAMES[f] + "): first frame after " + (fr == null ? "-" : (fr.t - t) + " ms")
              + ", shows its own tab", fr != null && fr.game() == f);
        return fr;
    }

    // --- Lights Out frame parsing: 5x5 lamp states + cursor
    static int[] lights(Frame f) {
        int bits = 0, cur = -1, r = 0;
        for (String line : f.s.split("\r\n")) {
            if (!line.contains("██████")) continue;
            if (r % 2 == 0) {
                Matcher m = Pattern.compile("(\033\\[1;38;5;51m▐)?\033\\[38;5;(\\d+)m██████").matcher(line);
                int c = 0;
                while (m.find()) {
                    int row = r / 2;
                    if (m.group(2).equals("226")) bits |= 1 << (row * 5 + c);
                    if (m.group(1) != null) cur = row * 5 + c;
                    c++;
                }
                if (c != 5) return null;
            }
            r++;
        }
        return r == 10 ? new int[] { bits, cur } : null;
    }

    static int lmask(int i) {
        int r = i / 5, c = i % 5, m = 1 << i;
        if (r > 0) m |= 1 << (i - 5);
        if (r < 4) m |= 1 << (i + 5);
        if (c > 0) m |= 1 << (i - 1);
        if (c < 4) m |= 1 << (i + 1);
        return m;
    }

    static int num(String s, String regex) {
        Matcher m = Pattern.compile(regex).matcher(s);
        return m.find() ? Integer.parseInt(m.group(1)) : -1;
    }

    // --- Tic-Tac-Toe: cells 0 empty, 1 X, 2 O
    static int[] ttt(Frame f) {
        int[] b = new int[9];
        int i = 0;
        for (String line : f.plain().split("\n")) {
            if (!line.contains("┃")) continue;
            for (String c : line.trim().split("┃")) {
                c = c.trim();
                if (i < 9) b[i++] = c.equals("X") ? 1 : c.equals("O") ? 2 : 0;
            }
        }
        return i == 9 ? b : null;
    }

    // --- Mastermind: colour code -> peg 1..6
    static final String[] PEGC = { "238", "196", "46", "226", "33", "201", "51" };
    static int peg(String code) { for (int i = 0; i < 7; i++) if (PEGC[i].equals(code)) return i; return -1; }

    // rows[r] = {p0,p1,p2,p3,black,white} for scored rows; typed = pegs of the input row
    static List<int[]> mmRows(Frame f) {
        List<int[]> rows = new ArrayList<>();
        Pattern row = Pattern.compile("^ {3,4}\\d+  ");
        for (String line : f.s.split("\r\n")) {
            String pl = line.replaceAll("\033\\[[0-9;?]*[A-Za-z]", "");
            if (!row.matcher(pl).find() || pl.contains("·") || pl.contains("your guess")) continue;
            Matcher m = Pattern.compile("\033\\[38;5;(\\d+)m([●○])").matcher(line);
            int[] r = new int[6];
            int n = 0;
            while (m.find()) {
                if (n < 4) r[n] = peg(m.group(1));
                else if (m.group(1).equals("255")) r[4]++;
                else r[5]++;
                n++;
            }
            rows.add(r);
        }
        return rows;
    }

    static int[] mmLine(Frame f, String marker) {         // the 4 pegs on the line containing marker
        for (String line : f.s.split("\r\n")) {
            if (!line.contains(marker)) continue;
            Matcher m = Pattern.compile("\033\\[38;5;(\\d+)m[●○]").matcher(line);
            int[] r = new int[4];
            for (int i = 0; i < 4 && m.find(); i++) r[i] = peg(m.group(1));
            return r;
        }
        return null;
    }

    static int[] score(int[] g, int[] s) {
        int b = 0, t = 0;
        for (int i = 0; i < 4; i++) if (g[i] == s[i]) b++;
        for (int c = 1; c <= 6; c++) {
            int cg = 0, cs = 0;
            for (int i = 0; i < 4; i++) { if (g[i] == c) cg++; if (s[i] == c) cs++; }
            t += Math.min(cg, cs);
        }
        return new int[] { b, t - b };
    }

    static String head(Frame f) {                          // "x,y" of the snake head
        int y = 0;
        for (String line : f.s.split("\r\n")) {
            if (!line.contains("│")) continue;
            int k = line.indexOf("\033[38;5;226m██");
            if (k < 0) k = line.indexOf("\033[38;5;196m██");
            if (k >= 0) {
                String before = line.substring(0, k).replaceAll("\033\\[[0-9;]*[A-Za-z]", "");
                int col = (before.length() - 3) / 2;          // "  │" then 2 chars per cell
                return col + "," + y;
            }
            y++;
        }
        return "?";
    }

    void selfTest() throws Exception {
        Random rnd = new Random(12345);
        Frame f;

        out.println("== startup");
        f = next(1500);
        check("FPGA 0 sends a Snake frame after start", f != null && f.game() == 0 && f.plain().contains("SNAKE"));

        // ------------------------------------------------ Lights Out
        out.println("== FPGA 1  Lights Out");
        f = sw(1);
        int[] L = f == null ? null : lights(f);
        check("frame parses as a 5x5 board with the cursor in the middle", L != null && L[1] == 12);
        f = press('n');
        L = f == null ? null : lights(f);
        check("n: new puzzle, not dark, 0 moves", L != null && L[0] != 0 && num(f.plain(), "Moves: (\\d+)") == 0);
        if (L != null) {
            int bits = L[0], c = L[1], moves = 0;
            boolean ok = true;
            String why = "";
            for (int i = 0; i < 60 && ok; i++) {
                int a = rnd.nextInt(6);
                int k = "wasd  ".charAt(a);
                if (k == 'w') c = (c + 20) % 25;
                if (k == 's') c = (c + 5) % 25;
                if (k == 'a') c = c / 5 * 5 + (c % 5 + 4) % 5;
                if (k == 'd') c = c / 5 * 5 + (c % 5 + 1) % 5;
                boolean solved = bits == 0;
                if (k == ' ' && !solved) { bits ^= lmask(c); moves++; }
                f = press(k == ' ' && i % 2 == 0 ? 13 : k);
                int[] g = f == null ? null : lights(f);
                if (g == null || g[0] != bits || g[1] != c || num(f.plain(), "Moves: (\\d+)") != moves) {
                    ok = false;
                    why = " (step " + i + " key " + (char) k + ": got " + (g == null ? "no frame" : Integer.toHexString(g[0]) + "/" + g[1])
                          + " want " + Integer.toHexString(bits) + "/" + c + ")";
                }
            }
            check("60 random moves/presses (space and enter) match the model" + why, ok);
        }
        // fast typing: keys back to back without waiting for frames (key repeat, fast fingers)
        L = f == null ? null : lights(f);           // f = newest frame from the loop above
        check("board readable before the burst", L != null);
        if (L != null) {
            int bits = L[0], c = L[1];
            for (int i = 0; i < 40; i++) {
                int k = "wasd ".charAt(rnd.nextInt(5));
                if (k == 'w') c = (c + 20) % 25;
                if (k == 's') c = (c + 5) % 25;
                if (k == 'a') c = c / 5 * 5 + (c % 5 + 4) % 5;
                if (k == 'd') c = c / 5 * 5 + (c % 5 + 1) % 5;
                if (k == ' ' && bits != 0) bits ^= lmask(c);
                key(k);
            }
            f = settle(500);
            int[] g = f == null ? null : lights(f);
            check("40 keys sent back to back: none lost, final board and cursor match the model"
                  + (g == null ? " (no frame)" : " (got " + Integer.toHexString(g[0]) + "/" + g[1] + " want " + Integer.toHexString(bits) + "/" + c + ")"),
                  g != null && g[0] == bits && g[1] == c);
        }
        // persistence: leave and come back
        Frame before = f;
        sw(2);
        f = sw(1);
        int[] a = before == null ? null : lights(before), b = f == null ? null : lights(f);
        check("board and cursor unchanged after switching away and back", a != null && b != null && a[0] == b[0] && a[1] == b[1]);

        // ------------------------------------------------ Tic-Tac-Toe
        out.println("== FPGA 2  Tic-Tac-Toe");
        sw(2);
        f = press('n');
        int[] T = f == null ? null : ttt(f);
        check("n: empty board, 'Your move.'", T != null && Arrays.stream(T).sum() == 0 && f.plain().contains("Your move."));
        f = press('5');
        T = f == null ? null : ttt(f);
        int ai = f == null ? -1 : num(f.plain(), "The FPGA played (\\d)\\.");
        check("X takes the centre, FPGA answers in a corner (" + ai + ")", T != null && T[4] == 1 && (ai == 1 || ai == 3 || ai == 7 || ai == 9) && T[ai - 1] == 2);
        f = press('5');
        check("playing the centre again: 'That square is taken.'", f != null && f.plain().contains("That square is taken."));
        int sx = num(f.plain(), "you (\\d+) :"), so = num(f.plain(), ": (\\d+) FPGA"), sd = num(f.plain(), "draws (\\d+)");
        for (int t = 0; t < 5 && T != null; t++) {
            int free = -1;
            for (int i = 0; i < 9; i++) if (T[i] == 0) { free = i; break; }
            if (free < 0) break;
            f = press('1' + free);
            T = f == null ? null : ttt(f);
            String p = f == null ? "" : f.plain();
            if (p.contains("You win") || p.contains("FPGA wins") || p.contains("Draw.")) break;
        }
        String p = f == null ? "" : f.plain();
        int sx2 = num(p, "you (\\d+) :"), so2 = num(p, ": (\\d+) FPGA"), sd2 = num(p, "draws (\\d+)");
        check("game ends with a result and exactly one score goes up (" + sx2 + ":" + so2 + " d" + sd2 + ")",
              (p.contains("You win") || p.contains("FPGA wins") || p.contains("Draw.")) && (sx2 - sx) + (so2 - so) + (sd2 - sd) == 1);
        f = press('5');
        check("moves after the game ended are refused", f != null && ttt(f) != null && Arrays.equals(ttt(f), T));
        f = press('f');
        T = f == null ? null : ttt(f);
        check("f: FPGA opens and takes the centre", T != null && T[4] == 2 && Arrays.stream(T).sum() == 2 && f.plain().contains("The FPGA played 5."));
        f = press('1');
        int[] T1 = f == null ? null : ttt(f);
        sw(3);
        f = sw(2);
        check("board unchanged after switching away and back", T1 != null && f != null && Arrays.equals(ttt(f), T1));

        // ------------------------------------------------ Mastermind
        out.println("== FPGA 3  Mastermind");
        sw(3);
        f = press('n');
        check("n: new game, no rows, colour legend shown", f != null && mmRows(f).isEmpty() && f.plain().contains("Colours:"));
        press('1'); f = press('2');
        int[] in = f == null ? null : mmLine(f, "your guess");
        check("typing 1 2 shows them on the input row", in != null && in[0] == 1 && in[1] == 2 && in[2] == 0);
        f = press(127);
        in = f == null ? null : mmLine(f, "your guess");
        check("backspace removes the last peg", in != null && in[0] == 1 && in[1] == 0);
        f = press('c');
        in = f == null ? null : mmLine(f, "your guess");
        check("c clears the row", in != null && in[0] == 0);
        int[][] guesses = new int[10][4];
        int played = 0;
        for (int r = 0; r < 10; r++) {
            for (int i = 0; i < 4; i++) { guesses[r][i] = 1 + rnd.nextInt(6); f = press('0' + guesses[r][i]); }
            played++;
            if (f == null || f.plain().contains("Secret:")) break;
        }
        int[] sec = f == null ? null : mmLine(f, "Secret:");
        List<int[]> rows = f == null ? new ArrayList<>() : mmRows(f);
        boolean sok = sec != null && rows.size() == played;
        String why = "";
        for (int r = 0; sok && r < played; r++) {
            int[] want = score(guesses[r], sec);
            for (int i = 0; i < 4; i++) if (rows.get(r)[i] != guesses[r][i]) { sok = false; why = " row " + r + " pegs"; }
            if (rows.get(r)[4] != want[0] || rows.get(r)[5] != want[1]) { sok = false; why = " row " + r + " score"; }
        }
        boolean won = f != null && f.plain().contains("Cracked it in " + played + "!");
        check("game over after " + played + " guesses, secret " + (sec == null ? "?" : Arrays.toString(sec))
              + " revealed, every row scored like the model" + why, sok && (won || (played == 10 && f.plain().contains("Out of guesses."))));
        // win one: guess the secret we now know
        f = press('n');
        Frame ng = f;
        // a fresh secret is unknown; just check the new game is clean
        check("n after the end: clean board", ng != null && mmRows(ng).isEmpty() && !ng.plain().contains("Secret:"));

        // ------------------------------------------------ Snake
        out.println("== FPGA 0  Snake");
        f = sw(0);
        check("Snake is paused after being switched away", f != null && f.plain().contains("PAUSED"));
        Frame quiet = next(600);
        check("no frames while paused", quiet == null);
        f = press('p');
        check("p resumes", f != null && !f.plain().contains("PAUSED"));
        Frame f1 = next(500), f2 = next(500);
        check("the FPGA's own timer moves the snake (" + (f1 == null ? "?" : head(f1)) + " -> " + (f2 == null ? "?" : head(f2)) + ")",
              f1 != null && f2 != null && !head(f1).equals(head(f2)));
        long ta = f2 == null ? 0 : f2.t;
        Frame f3 = next(500);
        check("tick interval about 170 ms at length 3 (" + (f3 == null ? "?" : (f3.t - ta)) + " ms)", f3 != null && f3.t - ta > 100 && f3.t - ta < 300);
        // die: if already dead from an earlier run this is fine too
        if (f3 != null && !f3.plain().contains("GAME OVER")) {
            key('w');
            Frame g = null;
            long end = now() + 4000;
            while (now() < end && (g = next(500)) != null && !g.plain().contains("GAME OVER")) { }
            check("steering up hits the wall: GAME OVER", g != null && g.plain().contains("GAME OVER"));
        }
        f = press('n');
        check("n starts a new game (score 0, length 3)", f != null && f.plain().contains("Score: 0    Length: 3"));
        f = press('p');
        check("p pauses", f != null && f.plain().contains("PAUSED"));

        // ------------------------------------------------ switching stress
        out.println("== switching");
        int bad = 0, n = 0, slow = 0;
        long worst = 0;
        long badBefore = fails;
        for (int i = 0; i < 60; i++) {
            int to;
            do { to = rnd.nextInt(4); } while (to == cur);
            long t = now();
            switchTo(to);
            Frame fr = next(1000);
            n++;
            if (fr == null || fr.game() != to) bad++;
            else { worst = Math.max(worst, fr.t - t); if (fr.t - t > 200) slow++; }
            if (rnd.nextInt(3) == 0) {                    // and some keys in between
                String ks = "wasd 123456n";
                int k = ks.charAt(rnd.nextInt(ks.length()));
                if (to == 0 && k == 'n') k = 'p';
                key(k);
            }
            settle(rnd.nextInt(80));
        }
        check(n + " random switches (with keys in between): every first frame from the right game, worst "
              + worst + " ms, " + slow + " over 200 ms", bad == 0 && fails == badBefore);
        check("no damaged frames (" + dropped + " dropped, " + trimmed + " trimmed, " + framesIn + " frames)", dropped == 0);

        out.println(fails == 0 ? "\nALL " + checks + " CHECKS PASSED" : "\n" + fails + " OF " + checks + " CHECKS FAILED");
    }

    // ---------------------------------------------------------------- stress (-stress <s>)
    void stress(int secs) throws Exception {
        Random rnd = new Random();
        long end = now() + secs * 1000L;
        int keys = 0, wrong = 0;
        long lastSwitch = 0;
        while (now() < end) {
            for (Frame f : poll(5)) if (f.game() != cur) wrong++;
            int r = rnd.nextInt(100);
            if (r < 3 && now() - lastSwitch > 150) {
                int to;
                do { to = rnd.nextInt(4); } while (to == cur);
                switchTo(to);
                lastSwitch = now();
            } else if (r < 40) {
                String ks = "wasd \r123456789nfc\177p";
                int k = ks.charAt(rnd.nextInt(ks.length()));
                if (cur == 0 && (k == 'n' || k == ' ')) k = 'w';       // keep the snake alive-ish
                key(k);
                keys++;
            }
        }
        for (Frame f : poll(300)) if (f.game() != cur) wrong++;
        out.println("stress: " + secs + " s, " + switches + " switches, " + keys + " keys, " + framesIn + " frames, "
                    + wrong + " from the wrong game, " + dropped + " damaged, " + trimmed + " trimmed");
        out.println(wrong == 0 && dropped == 0 ? "STRESS PASSED" : "STRESS FAILED");
    }

    // ---------------------------------------------------------------- main
    public static void main(String[] args) {
        PrintStream log = System.err;
        Video4 z = null;
        boolean claimed = false;
        String mode = "play";
        int secs = 0;
        try {
            OutputStream rec = null;
            for (int i = 0; i < args.length; i++) {
                if (args[i].equals("-rec") && i + 1 < args.length) rec = new BufferedOutputStream(new FileOutputStream(args[++i]));
                else if (args[i].equals("-test")) mode = "test";
                else if (args[i].equals("-stress") && i + 1 < args.length) { mode = "stress"; secs = Integer.parseInt(args[++i]); }
                else throw new Exception("unknown argument " + args[i]);
            }
            LibusbJava.usb_init();
            ZtexScanBus1 bus = new ZtexScanBus1(ZtexDevice1.ztexVendorId, ZtexDevice1.ztexProductId, true, false, 1);
            if (bus.numberOfDevices() <= 0) {
                log.println("No ZTEX board found. Is it powered and attached to WSL?\n  usbipd attach --wsl --busid <busid> --auto-attach");
                System.exit(1);
            }
            z = new Video4(bus.device(0));
            z.rec = rec;
            log.println("fast-config firmware ... " + z.uploadFirmware("../lib/ucecho.ihx", true) + " ms");
            for (int f = 0; f < 4; f++) {
                z.selectFpga(f);
                log.println("FPGA " + f + ": " + NAMES[f] + " ... " + z.configureFpga("bit/" + BITS[f], true) + " ms");
            }
            log.println("streaming firmware ... " + z.uploadFirmware("fw/videofw4.ihx", true) + " ms");
            z.trySetConfiguration(1);
            z.claimInterface(0);
            claimed = true;
            z.selectFpga(0);
            z.vendorCommand(0x60, "start streaming", 0, 0);
            z.t0 = System.currentTimeMillis();
            z.startReader();
            if (mode.equals("test")) z.selfTest();
            else if (mode.equals("stress")) z.stress(secs);
            else z.play();
        } catch (Exception e) {
            log.println("\033[0m\nError: " + e);
        } finally {
            if (z != null && z.t0 != 0) {
                double s = (System.currentTimeMillis() - z.t0) / 1000.0;
                log.printf("received %d bytes in %d USB reads over %.1f s; %d frames, %d trimmed, %d damaged, %d switches%n",
                           z.bytes, z.reads, s, z.framesIn, z.trimmed, z.dropped, z.switches);
            }
            try { if (z != null && z.rec != null) z.rec.close(); } catch (IOException e) { }
            try { if (claimed) z.releaseInterface(0); } catch (Exception e) { }
        }
        System.exit(z != null && z.fails > 0 ? 1 : 0);
    }
}
