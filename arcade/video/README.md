# FPGA-rendered Snake ("option 2")

In this version **the FPGA draws the screen**. FPGA 0 runs Snake with its own game timer and
renders every frame as ANSI/UTF-8 terminal text (box drawing, colours, score). The frames
stream through the FX2's high-speed slave FIFO. The PC program knows nothing about the game:
it copies bytes from USB to the terminal and forwards key presses.

```bash
cd arcade/video
./play.sh        # arrows/WASD steer, p pause, n new game, q quit
./build.sh       # firmware (SDCC) + bitstream (ISE, ~2.5 min) + host
./build.sh none  # firmware + host only: needed once, the firmware is not shipped
```
Startup takes ~9 s (two firmware switches, each followed by a USB re-attach through usbipd).

## Pieces
| File | What it does |
|---|---|
| `fw/videofw.c` | FX2 firmware: EP2 8-bit AUTOIN slave FIFO (cmd 0x60 starts it), key byte to port C (cmd 0x61) |
| `hdl/video_top.vhd` | sequencer (ms timer, keys) + **renderer** (string ROM, walks the board) + FIFO writer |
| `../hdl/game_snake.vhd` | the same game core as the arcade, unchanged; the renderer reads its register map |
| `host/Video.java` | loads everything, then `bulk_read → stdout` and `key → vendor command` |

## How a frame gets to your screen
1. The sequencer's millisecond counter (30 MHz IFCLK) decides that a tick is due (170 ms, getting faster as the snake grows).
2. It sends `'t'` to the game core and waits for it to finish.
3. The renderer snapshots head, food, length and status, then emits ~1.7 KB:
   segments from a ROM (`ESC[H`, title, borders `┌─┐│└┘`, `██`, `()`, status line), numbers
   converted to decimal by repeated subtraction, and one cell at a time from the occupancy bitmap.
4. The writer puts each byte on FD[7:0] with SLWR (at most one byte per 4 clocks, checking the
   FIFO-full flag) and ends the frame with PKTEND, so the FX2 sends the short packet right away.
5. The PC collects one whole frame (up to `ESC[J`) and prints it in a single write, in the
   terminal's alternate screen. That's all it does.

Keys go the other way: vendor command 0x61 puts `toggle|key` on port C. The FPGA acts on a
stable change of bit 7, so pressing the same key twice still produces two events.

## Loading trick (SDCC 4.0 workaround)
Firmware built with SDCC 4.0 can't do ZTEX's high-speed FPGA configuration (it falls back
to ~20 s per FPGA). So the host configures FPGA 0 with ZTEX's shipped `ucecho.ihx` first,
then uploads `videofw.ihx`. The FPGAs keep their configuration across the switch.

## Measured
- 1.7 KB per frame, ~6 frames/s at the start, 5–6 KB/s over USB (the path can do ~23 MB/s).
- 533 slices (2.3% of one XC6SLX150), timing met at 30 MHz.
- Tested: frames are valid UTF-8; the timer moves the snake; w/a/s/d steering, pause, wall death
  and restart all work.

## Diagnosing display glitches
```bash
./play.sh -rec snake.rec              # play; press ! the moment a glitch shows
./replay.py snake.rec                 # timing stats, bursts, events around each !
./replay.py snake.rec --play 0.1      # replay at 1/10 speed in the terminal
```
If several frames arrive at once, the host draws only the newest one (counted as "skipped").
