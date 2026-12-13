// Host for the FPGA-rendered Snake. Knows nothing about the game:
//   1. ZTEX's shipped ucecho firmware -> fast-configure FPGA 0 with bit/snake-video.bit
//   2. switch the FX2 to our streaming firmware (FPGAs keep their configuration)
//   3. copy every byte from EP2 to the terminal, and send key presses with vendor command 0x61
import java.io.*;
import ch.ntb.usb.*;
import ztex.*;

class Video extends Ztex1v1 {
    Video(ZtexDevice1 d) throws UsbException { super(d); }

    static int readKey() throws IOException {
        int c = System.in.read();
        if (c == 27) {
            try { Thread.sleep(15); } catch (InterruptedException e) { }
            if (System.in.available() >= 2) {
                int b = System.in.read(), k = System.in.read();
                if (b == '[' || b == 'O') {
                    if (k == 'A') return 'w';
                    if (k == 'B') return 's';
                    if (k == 'C') return 'd';
                    if (k == 'D') return 'a';
                }
            }
            return -2;
        }
        return c;
    }

    public static void main(String[] args) {
        PrintStream log = System.err;
        FileOutputStream term = new FileOutputStream(FileDescriptor.out);
        Video z = null;
        boolean claimed = false;
        long bytes = 0, reads = 0, frames = 0, skipped = 0, dropped = 0, marks = 0, t0 = 0;
        OutputStream rec = null;          // -rec <file>: every received frame with timestamps (see replay.py)
        try {
            if (args.length >= 2 && args[0].equals("-rec")) {
                rec = new BufferedOutputStream(new FileOutputStream(args[1]));
                log.println("recording to " + args[1] + "   (press ! when you see a glitch)");
            }
            LibusbJava.usb_init();
            ZtexScanBus1 bus = new ZtexScanBus1(ZtexDevice1.ztexVendorId, ZtexDevice1.ztexProductId, true, false, 1);
            if (bus.numberOfDevices() <= 0) {
                log.println("No ZTEX board found. Is it powered and attached to WSL?");
                System.exit(1);
            }
            z = new Video(bus.device(0));
            log.println("fast-config firmware ... " + z.uploadFirmware("../lib/ucecho.ihx", true) + " ms");
            z.selectFpga(0);
            log.println("FPGA 0: snake-video.bit ... " + z.configureFpga("bit/snake-video.bit", true) + " ms");
            log.println("streaming firmware ... " + z.uploadFirmware("fw/videofw.ihx", true) + " ms");
            z.trySetConfiguration(1);
            z.claimInterface(0);
            claimed = true;
            z.selectFpga(0);
            z.vendorCommand(0x60, "start streaming", 0, 0);

            // alternate screen (no scrollback for the console to show stale frames from), clear, hide cursor
            term.write("\033[?1049h\033[2J\033[?25l".getBytes());
            term.flush();
            // USB reads run in their own thread with a LONG timeout. With short (2-20 ms) timeouts, a
            // packet arriving while a timed-out read was being cancelled was occasionally lost on the
            // host side (libusb 0.1 in the ZTEX jar and/or the usbipd/vhci unlink path; not pinned
            // down). It was always the first packet of a frame, so the frame had no ESC[H and appeared
            // below the previous one: the "stacked copies" glitch.
            final Video zz = z;
            final java.util.concurrent.LinkedBlockingQueue<byte[]> q = new java.util.concurrent.LinkedBlockingQueue<>();
            Thread reader = new Thread(() -> {
                byte[] b = new byte[512];
                while (true) {
                    int r = LibusbJava.usb_bulk_read(zz.handle(), 0x82, b, b.length, 60000);
                    if (r > 0) q.add(java.util.Arrays.copyOf(b, r));
                    else if (r != -110) {                       // not a timeout: don't spin
                        try { Thread.sleep(10); } catch (InterruptedException e) { return; }
                    }
                }
            });
            reader.setDaemon(true);

            // A frame arrives as several 512-byte USB packets. Collect whole frames (each ends with ESC[J)
            // and write a frame to the terminal in ONE write. If several frames arrive back to back,
            // draw only the newest one. A frame that doesn't start with ESC[H is damaged: drop it.
            byte[] acc = new byte[1 << 16];
            int alen = 0;
            byte[] pending = null;
            int toggle = 0;
            t0 = System.currentTimeMillis();
            reader.start();
            while (true) {
                // short wait while a frame is pending: only to see whether a newer one follows
                byte[] chunk = q.poll(pending != null ? 2 : 20, java.util.concurrent.TimeUnit.MILLISECONDS);
                long now = System.currentTimeMillis() - t0;
                if (chunk != null) {
                    int r = chunk.length;
                    bytes += r;
                    reads++;
                    if (alen + r > acc.length) alen = 0;              // never happens with ~1.7 KB frames
                    System.arraycopy(chunk, 0, acc, alen, r);
                    alen += r;
                    int start = 0;
                    for (int i = 0; i + 2 < alen; i++) {
                        if (acc[i] == 27 && acc[i + 1] == '[' && acc[i + 2] == 'J') {
                            byte[] f = java.util.Arrays.copyOfRange(acc, start, i + 3);
                            if (rec != null) { rec.write(("F " + now + " " + f.length + "\n").getBytes()); rec.write(f); }
                            if (f.length < 3 || f[0] != 27 || f[1] != '[' || f[2] != 'H') {
                                dropped++;                             // damaged frame: never draw it
                                if (rec != null) rec.write(("X " + now + "\n").getBytes());
                            } else {
                                if (pending != null) { skipped++; if (rec != null) rec.write(("S " + now + "\n").getBytes()); }
                                pending = f;
                            }
                            start = i + 3;
                            i += 2;
                        }
                    }
                    System.arraycopy(acc, start, acc, 0, alen - start);
                    alen -= start;
                } else if (pending != null) {                         // nothing newer: draw it
                    term.write(pending);
                    term.flush();
                    frames++;
                    if (rec != null) { rec.write(("D " + now + "\n").getBytes()); rec.flush(); }
                    pending = null;
                }
                while (System.in.available() > 0) {
                    int k = readKey();
                    if (k == 'q') return;
                    if (k == '!') {                                    // glitch marker in the recording
                        marks++;
                        if (rec != null) rec.write(("M " + now + "\n").getBytes());
                        continue;
                    }
                    if (k < 1 || k > 126) continue;
                    toggle ^= 0x80;
                    z.vendorCommand(0x61, "key", toggle | k, 0);
                }
            }
        } catch (Exception e) {
            log.println("\033[0m\nError: " + e.getMessage());
        } finally {
            try { term.write("\033[0m\033[?25h\033[?1049l".getBytes()); term.flush(); } catch (IOException e) { }
            if (t0 != 0) {
                double s = (System.currentTimeMillis() - t0) / 1000.0;
                log.printf("received %d bytes in %d USB reads over %.1f s (%.1f KB/s); drew %d frames, skipped %d stale, dropped %d damaged, %d marks%n",
                           bytes, reads, s, bytes / 1024.0 / s, frames, skipped, dropped, marks);
            }
            try { if (rec != null) rec.close(); } catch (IOException e) { }
            try { if (claimed) z.releaseInterface(0); } catch (Exception e) { }
        }
        System.exit(0);
    }
}
