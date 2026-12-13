# FPGA-rendered arcade, all four games (`video4`)

Each of the four XC6SLX150s runs one game **and draws its own screen** as ANSI/UTF-8 terminal text,
streamed through the FX2's slave FIFO. The PC program knows nothing about the games: it copies
frames to the terminal, forwards keys and tells the FX2 which FPGA to listen to.

```bash
cd arcade/video4
./play.sh                 # play (startup ~9 s)
./play.sh -test           # automated hardware test (38 checks, ~25 s)
./play.sh -stress 120     # random keys + switches for 120 s, checks every frame
./play.sh -rec f.rec      # play and record; analyse with  ../video/replay.py f.rec
./build.sh                # firmware + host + all 4 bitstreams in parallel (~3 min)
./build.sh none           # firmware + host only (needed once: the firmware is not shipped);  ./build.sh 1 3  = only those bitstreams
sim/sim.sh 2 "55~1f"      # ISim of one game with a key script, then: python3 sim/frames.py sim/out_2.txt --all
```

| Key | |
|---|---|
| **Tab / Shift-Tab**, **F1-F4**, Alt+1-4 | switch game (= switch FPGA) |
| Snake (F1) | arrows/WASD steer, p pause, n new game. Pauses itself when you switch away. |
| Lights Out (F2) | arrows/WASD move, space/enter press, n new puzzle |
| Tic-Tac-Toe (F3) | 1-9 play, n new game (you start), f new game (FPGA starts) |
| Mastermind (F4) | 1-6 add peg, backspace undo, c clear row, n new game |
| q | quit |

Every game keeps its state while you're on another one (it's still running on its own FPGA).

## Pieces
| File | What it does |
|---|---|
| `hdl/vid_pkg.vhd` | string-ROM helpers, ANSI snippets, the common header (tab bar + title box) and footer |
| `hdl/vid_core.vhd` | common to every game (one copy in each bitstream): FIFO writer, emitter (ROM segment / byte / decimal number / end of frame), key decoder + 16-key FIFO, ms tick, CS handling |
| `hdl/vg_<game>.vhd` | per game: its string ROM, sequencer (keys, timer, UI state such as the Lights Out cursor) and renderer (walks the core's registers) |
| `../hdl/game_*.vhd` | the unchanged game cores from the PC-drawn arcade |
| `hdl/video4_top.vhd` | `GAME` generic (0-3) picks the game; `MS_CYCLES` is shortened in simulation |
| `fw/videofw4.c` | `../video/fw/videofw.c` + FIFO reset inside `select_fpga` (PRE_FPGA_SELECT hook) |
| `host/Video4.java` | loading, reader thread, frame assembly, switching, `-test`, `-stress` |
| `sim/` | ISim testbench (FX2 FIFO model + key script) and `frames.py` |

## How switching works
1. The host calls `selectFpga(n)` (vendor command 0x51). The firmware deselects all FPGAs, **resets the
   EP2 FIFO** and selects FPGA n, so nothing of the old FPGA's frame is left in the FX2.
2. The host ignores USB data for 40 ms (leftovers already on their way) and clears the screen.
3. The FPGA sees CS go high and waits 60 ms (`sel_ok`). It then redraws the whole screen. Its FIFO
   writer only starts passing bytes at the **start** of a frame, so the host never gets half a frame.
   While deselected, the writer just throws bytes away, so a hidden game never stalls.
4. Keys reach all four FPGAs (port C), but only the one with `sel_ok` takes them.

Measured: the first frame arrives 61-66 ms after a switch.

## Tests run (2026-11-23)
- ISim of each game: frames well-formed UTF-8, gameplay, deselect/reselect, burst typing (keys 5 µs apart).
- `-test` on hardware: **38/38 passed**, run several times. It checks all four games against models: 60 random Lights
  Out moves, a 40-key burst, TTT AI/illegal/score, Mastermind scoring of all 10 rows, the Snake timer/pause/wall,
  state kept across switches, and 60 random switches (each first frame from the right game).
- `-stress 120` x3 with recording: ~380 switches and ~9500 keys per run. **0 frames from the wrong game, 0 damaged,
  0 malformed** (`replay.py`).
- Interactive path through a pseudo-terminal: Tab, Shift-Tab, F-keys (xterm `ESC O P`, vt `ESC[13~`, Linux
  console `ESC[[D`), Alt+2, arrows, backspace, quit (terminal restored).

## Size
Slices per bitstream, out of 23,038 in one XC6SLX150: Snake 564 (2.4%), Lights 228 (1.0%), TTT 382 (1.7%),
Mastermind 350 (1.5%). Timing met at 30 MHz.
