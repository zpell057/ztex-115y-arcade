// FPGA Arcade: host side. The game logic lives in the FPGAs; this program only sends
// keypresses and draws the state it reads back.
// Protocol (see hdl/arcade_top.vhd): 0x00 = arm, 0x01..0x7F = command,
// 0x80+n = read register n (register 0 = sequence counter).
import java.io.*;
import java.nio.charset.StandardCharsets;
import ch.ntb.usb.*;
import ztex.*;

class Arcade extends Ztex1v1 {
    static final String[] BITS  = { "snake.bit", "lights.bit", "ttt.bit", "mastermind.bit" };
    static final char[]   IDS   = { 'S', 'L', 'T', 'M' };
    static final String[] NAMES = { "Snake", "Lights Out", "Tic-Tac-Toe", "Mastermind" };
    static final int PAD = 16;          // repeated command bytes: gives the FPGA time to finish

    static final int K_UP = 1001, K_DOWN = 1002, K_RIGHT = 1003, K_LEFT = 1004;
    static final PrintStream out = new PrintStream(new FileOutputStream(FileDescriptor.out), true, StandardCharsets.UTF_8);
    static final String E = "\033[", RST = E + "0m", BOLD = E + "1m", DIM = E + "2m";
    static String fg(int c) { return E + "38;5;" + c + "m"; }
    static String bg(int c) { return E + "48;5;" + c + "m"; }

    int cur = -1;
    int[] lastSeq = new int[4];

    Arcade(ZtexDevice1 d) throws UsbException { super(d); }

    // ---------------------------------------------------------------- USB protocol
    void sel(int f) throws Exception {
        if (f != cur) { selectFpga(f); cur = f; }
    }

    byte[] xfer(byte[] o) throws Exception {
        int w = LibusbJava.usb_bulk_write(handle(), 0x04, o, o.length, 1000);
        if (w < 0) throw new UsbException("USB write failed: " + LibusbJava.usb_strerror());
        byte[] in = new byte[o.length];
        int n = 0, tries = 0;
        while (n < o.length) {
            byte[] t = new byte[512];
            int r = LibusbJava.usb_bulk_read(handle(), 0x82, t, 512, 1000);
            if (r < 0) throw new UsbException("USB read failed: " + LibusbJava.usb_strerror());
            System.arraycopy(t, 0, in, n, Math.min(r, o.length - n));
            n += r;
            if (++tries > 8) throw new UsbException("short USB read");
        }
        return in;
    }

    int[] state(int n) throws Exception {
        byte[] o = new byte[n];
        for (int i = 0; i < n; i++) o[i] = (byte) (0x80 + i);
        byte[] in = xfer(o);
        int[] r = new int[n];
        for (int i = 0; i < n; i++) r[i] = in[i] & 255;
        lastSeq[cur] = r[0];
        return r;
    }

    int[] cmd(int c, int n) throws Exception {
        int expect = (lastSeq[cur] + 1) & 255;
        for (int attempt = 0; attempt < 4; attempt++) {
            byte[] o = new byte[1 + PAD + n];
            o[0] = 0;
            for (int k = 1; k <= PAD; k++) o[k] = (byte) c;
            for (int i = 0; i < n; i++) o[1 + PAD + i] = (byte) (0x80 + i);
            byte[] in = xfer(o);
            int[] r = new int[n];
            for (int i = 0; i < n; i++) r[i] = in[1 + PAD + i] & 255;
            if (r[0] == expect) { lastSeq[cur] = r[0]; return r; }
            for (int k = 0; k < 3; k++) {            // maybe it just needed a moment
                r = state(n);
                if (r[0] == expect) return r;
            }
        }
        throw new Exception("FPGA " + cur + " did not respond to command " + c);
    }

    // ---------------------------------------------------------------- keyboard
    static int readKey() throws IOException {
        int c = System.in.read();
        if (c == 27) {
            try { Thread.sleep(15); } catch (InterruptedException e) { }
            if (System.in.available() >= 2) {
                int b = System.in.read(), k = System.in.read();
                if (b == '[' || b == 'O') {
                    if (k == 'A') return K_UP;
                    if (k == 'B') return K_DOWN;
                    if (k == 'C') return K_RIGHT;
                    if (k == 'D') return K_LEFT;
                }
                return -2;
            }
        }
        return c;
    }

    static int pollKey() throws IOException {
        return System.in.available() > 0 ? readKey() : -1;
    }

    static void screen(StringBuilder sb) {
        out.print(E + "H" + sb.toString().replace("\n", E + "K\n") + E + "J");
        out.flush();
    }

    static String title(String t, int color) {
        return "\n  " + BOLD + fg(color) + "╔" + "═".repeat(t.length() + 2) + "╗\n  ║ " + t + " ║\n  ╚"
               + "═".repeat(t.length() + 2) + "╝" + RST + "\n\n";
    }

    // ---------------------------------------------------------------- Snake (FPGA 0)
    void snake() throws Exception {
        sel(0);
        int[] s = cmd('N', 52);
        long next = System.currentTimeMillis();
        while (true) {
            int k;
            while ((k = pollKey()) != -1) {
                if (k == 'q') return;
                if (s[10] != 0) {
                    if (k == 'n' || k == ' ') { s = cmd('N', 52); next = System.currentTimeMillis(); }
                    continue;
                }
                int d = 0;
                if (k == K_UP || k == 'w') d = 'w';
                if (k == K_DOWN || k == 's') d = 's';
                if (k == K_LEFT || k == 'a') d = 'a';
                if (k == K_RIGHT || k == 'd') d = 'd';
                if (d != 0) cmd(d, 1);
            }
            long now = System.currentTimeMillis();
            int len = s[8] | (s[9] << 8);
            int interval = Math.max(70, 170 - (len - 3) * 4);
            if (s[10] == 0 && now >= next) {
                s = cmd('t', 52);
                next = now + interval;
                drawSnake(s);
            } else if (s[10] != 0) {
                drawSnake(s);
                Thread.sleep(30);
            } else {
                Thread.sleep(3);
            }
        }
    }

    void drawSnake(int[] s) {
        int w = s[2], h = s[3];
        int head = s[4] | (s[5] << 8), food = s[6] | (s[7] << 8), len = s[8] | (s[9] << 8);
        StringBuilder sb = new StringBuilder(title("SNAKE  ·  running on FPGA 0", 46));
        sb.append("  Score: ").append(BOLD).append(len - 3).append(RST)
          .append("    Length: ").append(len).append("\n");
        sb.append("  ").append(fg(240)).append("┌").append("──".repeat(w)).append("┐").append(RST).append("\n");
        for (int y = 0; y < h; y++) {
            sb.append("  ").append(fg(240)).append("│").append(RST);
            for (int x = 0; x < w; x++) {
                int p = y * w + x;
                boolean occ = ((s[16 + p / 8] >> (p % 8)) & 1) != 0;
                if (p == head) sb.append(fg(s[10] == 1 ? 196 : 226)).append("██").append(RST);
                else if (occ) sb.append(fg(40)).append("██").append(RST);
                else if (p == food) sb.append(fg(196)).append("()").append(RST);
                else sb.append("  ");
            }
            sb.append(fg(240)).append("│").append(RST).append("\n");
        }
        sb.append("  ").append(fg(240)).append("└").append("──".repeat(w)).append("┘").append(RST).append("\n\n");
        if (s[10] == 1) sb.append("  ").append(BOLD).append(fg(196)).append("GAME OVER").append(RST).append("   n = play again, q = menu\n");
        else if (s[10] == 2) sb.append("  ").append(BOLD).append(fg(46)).append("YOU FILLED THE BOARD!").append(RST).append("   n = again, q = menu\n");
        else sb.append(DIM).append("  arrows/WASD steer   q = menu").append(RST).append("\n");
        screen(sb);
    }

    // ---------------------------------------------------------------- Lights Out (FPGA 1)
    void lights() throws Exception {
        sel(1);
        int[] s = cmd('N', 8);
        int cx = 2, cy = 2;
        while (true) {
            int bits = s[2] | (s[3] << 8) | (s[4] << 16) | (s[5] << 24);
            StringBuilder sb = new StringBuilder(title("LIGHTS OUT  ·  running on FPGA 1", 220));
            sb.append("  Turn every light off. Pressing a light toggles it and its neighbours.\n\n");
            for (int r = 0; r < 5; r++) {
                for (int line = 0; line < 2; line++) {
                    sb.append("    ");
                    for (int c = 0; c < 5; c++) {
                        boolean on = ((bits >> (r * 5 + c)) & 1) != 0;
                        boolean sel = (r == cy && c == cx);
                        sb.append(sel ? BOLD + fg(51) + "▐" : " ");
                        sb.append(on ? fg(226) + "██████" : fg(237) + "██████");
                        sb.append(sel ? fg(51) + "▌" : " ").append(RST);
                    }
                    sb.append("\n");
                }
                sb.append("\n");
            }
            sb.append("  Moves: ").append(BOLD).append(s[6]).append(RST).append("\n\n");
            if (s[7] != 0) sb.append("  ").append(BOLD).append(fg(46)).append("SOLVED in ").append(s[6]).append(" moves!").append(RST).append("   n = new puzzle, q = menu\n");
            else sb.append(DIM).append("  arrows/WASD move   space/enter press   n new puzzle   q menu").append(RST).append("\n");
            screen(sb);

            int k = readKey();
            if (k == 'q') return;
            if (k == 'n') s = cmd('N', 8);
            if (k == K_UP || k == 'w') cy = (cy + 4) % 5;
            if (k == K_DOWN || k == 's') cy = (cy + 1) % 5;
            if (k == K_LEFT || k == 'a') cx = (cx + 4) % 5;
            if (k == K_RIGHT || k == 'd') cx = (cx + 1) % 5;
            if (k == ' ' || k == '\n' || k == '\r') s = cmd(cy * 5 + cx + 1, 8);
        }
    }

    // ---------------------------------------------------------------- Tic-Tac-Toe (FPGA 2)
    void ttt() throws Exception {
        sel(2);
        int[] s = cmd('N', 17);
        while (true) {
            StringBuilder sb = new StringBuilder(title("TIC-TAC-TOE  ·  you vs FPGA 2", 39));
            sb.append("  You: ").append(fg(51)).append(BOLD).append("X").append(RST)
              .append("   FPGA: ").append(fg(203)).append(BOLD).append("O").append(RST)
              .append("        Score  you ").append(s[13]).append(" : ").append(s[14]).append(" FPGA   (draws ").append(s[15]).append(")\n\n");
            for (int r = 0; r < 3; r++) {
                sb.append("      ");
                for (int c = 0; c < 3; c++) {
                    int i = r * 3 + c, v = s[2 + i];
                    boolean lastMove = (s[12] == i + 1);
                    String cell = v == 1 ? fg(51) + BOLD + " X " : v == 2 ? fg(203) + BOLD + (lastMove ? E + "4m" : "") + " O " : DIM + " " + (i + 1) + " ";
                    sb.append(cell).append(RST);
                    if (c < 2) sb.append(fg(240)).append("┃").append(RST);
                }
                sb.append("\n");
                if (r < 2) sb.append("      ").append(fg(240)).append("━━━╋━━━╋━━━").append(RST).append("\n");
            }
            sb.append("\n");
            String msg;
            switch (s[11]) {
                case 1:  msg = BOLD + fg(46) + "You win! " + RST + "(the FPGA is sulking)"; break;
                case 2:  msg = BOLD + fg(196) + "The FPGA wins." + RST; break;
                case 3:  msg = BOLD + fg(226) + "Draw." + RST; break;
                default: msg = s[16] != 0 ? fg(196) + "That square is taken." + RST
                             : s[12] != 0 ? "The FPGA played " + s[12] + ". Your move." : "Your move.";
            }
            sb.append("  ").append(msg).append("\n\n");
            sb.append(DIM).append("  1-9 play   n new game (you start)   f new game (FPGA starts)   q menu").append(RST).append("\n");
            screen(sb);

            int k = readKey();
            if (k == 'q') return;
            if (k == 'n') s = cmd('N', 17);
            if (k == 'f') s = cmd('F', 17);
            if (k >= '1' && k <= '9') s = cmd(k, 17);
        }
    }

    // ---------------------------------------------------------------- Mastermind (FPGA 3)
    static final int[] PEG = { 0, 196, 46, 226, 33, 201, 51 };

    static String peg(int v) {
        return v == 0 ? fg(238) + "○" + RST : fg(PEG[v]) + "●" + RST;
    }

    void mastermind() throws Exception {
        sel(3);
        int[] s = cmd('N', 96);
        while (true) {
            StringBuilder sb = new StringBuilder(title("MASTERMIND  ·  FPGA 3 has a secret", 201));
            sb.append("  Guess the 4-peg code (6 colours, repeats allowed) in 10 tries.\n");
            sb.append("  ").append(fg(255)).append("●").append(RST).append(" right colour, right place   ")
              .append(fg(245)).append("○").append(RST).append(" right colour, wrong place\n\n");
            int rows = s[2];
            for (int r = 0; r < 10; r++) {
                sb.append(String.format("   %2d  ", r + 1));
                if (r < rows) {
                    for (int p = 0; p < 4; p++) sb.append(peg(s[16 + 8 * r + p])).append(" ");
                    sb.append("   ");
                    int b = s[16 + 8 * r + 4], w = s[16 + 8 * r + 5];
                    for (int i = 0; i < b; i++) sb.append(fg(255)).append("●").append(RST);
                    for (int i = 0; i < w; i++) sb.append(fg(245)).append("○").append(RST);
                } else if (r == rows && s[3] == 0) {
                    for (int p = 0; p < 4; p++) sb.append(peg(s[5 + p])).append(" ");
                    sb.append(DIM).append("  ← your guess").append(RST);
                } else {
                    sb.append(DIM).append("· · · ·").append(RST);
                }
                sb.append("\n");
            }
            sb.append("\n");
            if (s[3] != 0) {
                sb.append("  Secret: ");
                for (int p = 0; p < 4; p++) sb.append(peg(s[9 + p])).append(" ");
                sb.append("   ").append(s[3] == 1 ? BOLD + fg(46) + "Cracked it in " + rows + "!" : BOLD + fg(196) + "Out of guesses.")
                  .append(RST).append("   n = new game, q = menu\n");
            } else {
                sb.append("  Colours: ");
                for (int v = 1; v <= 6; v++) sb.append(v).append("=").append(peg(v)).append("  ");
                sb.append("\n");
            }
            sb.append("\n").append(DIM).append("  1-6 add peg   backspace undo   n new game   q menu").append(RST).append("\n");
            screen(sb);

            int k = readKey();
            if (k == 'q') return;
            if (k == 'n') s = cmd('N', 96);
            if (k >= '1' && k <= '6') s = cmd(k, 96);
            if (k == 127 || k == 8) s = cmd(8, 96);
        }
    }

    // ---------------------------------------------------------------- self test (-test)
    int fails = 0;

    void check(String what, boolean ok) {
        out.println((ok ? "  ok    " : "  FAIL  ") + what);
        if (!ok) fails++;
    }

    static int lightsMask(int i) {
        int r = i / 5, c = i % 5, m = 1 << i;
        if (r > 0) m |= 1 << (i - 5);
        if (r < 4) m |= 1 << (i + 5);
        if (c > 0) m |= 1 << (i - 1);
        if (c < 4) m |= 1 << (i + 1);
        return m;
    }

    void selfTest() throws Exception {
        // --- Lights Out
        out.println("FPGA 1  Lights Out");
        sel(1);
        int[] s = cmd('N', 8);
        int bits = s[2] | (s[3] << 8) | (s[4] << 16) | (s[5] << 24);
        check("new puzzle: id 'L', not dark, 0 moves", s[1] == 'L' && bits != 0 && s[6] == 0 && s[7] == 0);
        int[] presses = { 0, 12, 24, 12, 7, 7, 3 };
        boolean allOk = true;
        for (int p : presses) {
            bits ^= lightsMask(p);
            s = cmd(p + 1, 8);
            int got = s[2] | (s[3] << 8) | (s[4] << 16) | (s[5] << 24);
            if (got != bits) allOk = false;
        }
        check("7 presses (incl. same cell twice in a row) match the model", allOk && s[6] == presses.length);

        // --- Tic-Tac-Toe
        out.println("FPGA 2  Tic-Tac-Toe");
        sel(2);
        s = cmd('N', 17);
        check("new game: id 'T', empty board", s[1] == 'T' && s[11] == 0 && s[12] == 0);
        s = cmd('5', 17);
        int ai = s[12];
        check("X takes centre, FPGA answers in a corner (" + ai + ")", s[6] == 1 && (ai == 1 || ai == 3 || ai == 7 || ai == 9) && s[1 + ai] == 2);
        s = cmd('5', 17);
        check("playing the same square again is flagged illegal", s[16] == 1);
        // force a block: X has 5; take the corner opposite the FPGA's, then threaten
        int opp = 10 - ai;                    // opposite corner: 1<->9, 3<->7
        s = cmd('0' + opp, 17);
        check("X plays opposite corner " + opp + ", game continues", s[11] == 0 && s[12] != 0);
        int empties = 0;
        for (int i = 0; i < 9; i++) if (s[2 + i] == 0) empties++;
        check("board has 5 empty squares after 2+2 moves", empties == 5);
        // play out the game with the first free square each time
        for (int t = 0; t < 5 && s[11] == 0; t++) {
            int f = 0;
            while (s[2 + f] != 0) f++;
            s = cmd('1' + f, 17);
        }
        check("game ended (status " + s[11] + "), scores " + s[13] + "/" + s[14] + "/" + s[15], s[11] != 0 && s[13] + s[14] + s[15] == 1);
        s = cmd('F', 17);
        check("'f': FPGA opens, takes the centre", s[6] == 2 && s[12] == 5);

        // --- Mastermind
        out.println("FPGA 3  Mastermind");
        sel(3);
        s = cmd('N', 96);
        check("new game: id 'M', 0 rows, secret hidden", s[1] == 'M' && s[2] == 0 && s[3] == 0 && s[9] == 0);
        s = cmd('1', 96); s = cmd('2', 96); s = cmd(8, 96);
        check("two pegs then backspace leaves 1 peg", s[4] == 1 && s[5] == 1 && s[6] == 0);
        s = cmd('C', 96);
        int[][] guesses = { {1,1,2,2}, {3,3,4,4}, {5,5,6,6}, {1,2,3,4}, {4,3,2,1}, {6,5,4,3}, {2,2,2,2}, {3,4,5,6}, {1,3,5,1}, {6,6,6,6} };
        int played = 0;
        for (int[] g : guesses) {
            if (s[3] != 0) break;
            for (int p : g) s = cmd('0' + p, 96);
            played++;
        }
        check("game over after " + played + " guesses (status " + s[3] + "), secret revealed",
              s[3] != 0 && s[9] >= 1 && s[9] <= 6 && s[2] == played);
        int[] sec = { s[9], s[10], s[11], s[12] };
        boolean scoreOk = true;
        for (int r = 0; r < played; r++) {
            int b = 0, w = 0, tot = 0;
            for (int i = 0; i < 4; i++) if (guesses[r][i] == sec[i]) b++;
            for (int c = 1; c <= 6; c++) {
                int cg = 0, cs = 0;
                for (int i = 0; i < 4; i++) { if (guesses[r][i] == c) cg++; if (sec[i] == c) cs++; }
                tot += Math.min(cg, cs);
            }
            w = tot - b;
            if (s[16 + 8 * r + 4] != b || s[16 + 8 * r + 5] != w) scoreOk = false;
            for (int i = 0; i < 4; i++) if (s[16 + 8 * r + i] != guesses[r][i]) scoreOk = false;
        }
        check("all " + played + " rows stored and scored like the model (secret " + sec[0] + sec[1] + sec[2] + sec[3] + ")", scoreOk);

        // --- Snake
        out.println("FPGA 0  Snake");
        sel(0);
        s = cmd('N', 52);
        int head = s[4] | (s[5] << 8), food = s[6] | (s[7] << 8);
        int cells = 0;
        for (int j = 0; j < 36; j++) cells += Integer.bitCount(s[16 + j]);
        check("new game: id 'S', 24x12, head at (12,6), length 3, 3 cells set", s[1] == 'S' && s[2] == 24 && s[3] == 12 && head == 6 * 24 + 12 && s[8] == 3 && cells == 3);
        check("food on a free cell (" + food % 24 + "," + food / 24 + ")", food < 288 && ((s[16 + food / 8] >> (food % 8)) & 1) == 0);
        s = cmd('t', 52);
        check("tick moves right", (s[4] | (s[5] << 8)) == 6 * 24 + 13);
        cmd('a', 1);
        s = cmd('t', 52);
        check("reversing (left) is ignored", (s[4] | (s[5] << 8)) == 6 * 24 + 14 && s[11] == 1);
        cmd('w', 1);
        s = cmd('t', 52);
        cells = 0;
        for (int j = 0; j < 36; j++) cells += Integer.bitCount(s[16 + j]);
        check("turn up; still 3 cells (tail followed)", (s[4] | (s[5] << 8)) == 5 * 24 + 14 && (cells == 3 || s[8] == 4));
        int ticks = 0;
        while (s[10] == 0 && ticks < 20) { s = cmd('t', 52); ticks++; }
        check("runs into the top wall and dies (" + ticks + " ticks)", s[10] == 1);
        s = cmd('t', 52);
        check("no movement after death", s[10] == 1);
        // eat test: new game, steer towards the food
        s = cmd('N', 52);
        int eaten = 0;
        for (int step = 0; step < 400 && s[10] == 0 && eaten < 3; step++) {
            int h = s[4] | (s[5] << 8), fd = s[6] | (s[7] << 8);
            int hx = h % 24, hy = h / 24, fx = fd % 24, fy = fd / 24;
            int d = s[11];
            int want = fx > hx ? 1 : fx < hx ? 3 : fy > hy ? 2 : 0;
            if ((want ^ d) == 2) want = (d == 0 || d == 2) ? (hx < 23 ? 1 : 3) : (hy < 11 ? 2 : 0);
            cmd("wdsa".charAt(want), 1);
            int len0 = s[8];
            s = cmd('t', 52);
            if (s[8] == len0 + 1) eaten++;
        }
        cells = 0;
        for (int j = 0; j < 36; j++) cells += Integer.bitCount(s[16 + j]);
        check("snake ate " + eaten + " food, length " + s[8] + " = cells " + cells, eaten == 3 && s[8] == 6 && cells == 6);

        out.println(fails == 0 ? "\nALL TESTS PASSED" : "\n" + fails + " TEST(S) FAILED");
    }

    // ---------------------------------------------------------------- menu
    void menu() throws Exception {
        while (true) {
            StringBuilder sb = new StringBuilder(title("ZTEX 1.15y  ·  QUAD SPARTAN-6 ARCADE", 214));
            int[] col = { 46, 220, 39, 201 };
            for (int f = 0; f < 4; f++) {
                sb.append("    ").append(BOLD).append(fg(col[f])).append(f + 1).append(RST)
                  .append("  ").append(String.format("%-12s", NAMES[f]))
                  .append(DIM).append("  XC6SLX150 #").append(f).append(RST).append("\n");
            }
            sb.append("\n    ").append(DIM).append("q  quit").append(RST).append("\n");
            screen(sb);
            int k = readKey();
            if (k == 'q' || k == -1) return;
            if (k == '1') snake();
            if (k == '2') lights();
            if (k == '3') ttt();
            if (k == '4') mastermind();
            out.print(E + "2J");
        }
    }

    public static void main(String[] args) {
        Arcade z = null;
        boolean claimed = false;
        try {
            LibusbJava.usb_init();
            ZtexScanBus1 bus = new ZtexScanBus1(ZtexDevice1.ztexVendorId, ZtexDevice1.ztexProductId, true, false, 1);
            if (bus.numberOfDevices() <= 0) {
                System.err.println("No ZTEX board found. Is it powered, and attached to WSL?\n"
                                   + "  usbipd attach --wsl --busid <busid> --auto-attach");
                System.exit(1);
            }
            z = new Arcade(bus.device(0));
            if (!z.valid() || !z.dev().productString().equals("ucecho example for UFM 1.15y")) {
                out.println("Uploading USB firmware ... " + z.uploadFirmware("lib/ucecho.ihx", false) + " ms");
            }
            int n = Math.min(4, z.numberOfFpgas());
            if (n < 4) throw new Exception("expected 4 FPGAs, found " + n);
            for (int f = 0; f < 4; f++) {
                z.selectFpga(f);
                out.println("FPGA " + f + ": loading " + NAMES[f] + " ... " + z.configureFpga("bit/" + BITS[f], true) + " ms");
            }
            z.trySetConfiguration(1);
            z.claimInterface(0);
            claimed = true;
            for (int f = 0; f < 4; f++) {
                z.cur = -1;
                z.sel(f);
                int[] s = z.state(2);
                if (s[1] != IDS[f])
                    throw new Exception("FPGA " + f + " answered id " + s[1] + ", expected '" + IDS[f] + "'");
            }
            if (args.length > 0 && args[0].equals("-test")) {
                z.selfTest();
                return;
            }
            out.print(E + "?25l" + E + "2J");
            z.menu();
        } catch (Exception e) {
            out.println(RST + "\nError: " + e.getMessage());
        } finally {
            out.print(RST + E + "?25h\n");
            try { if (claimed) z.releaseInterface(0); } catch (Exception e) { }
        }
        System.exit(0);
    }
}
