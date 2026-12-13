# ZTEX 1.15y Quad Spartan-6 Arcade

Four FPGAs, four games. Each XC6SLX150 runs a different game **in hardware**: the rules,
state and AI are all VHDL. The PC only sends keypresses and draws what it reads back.

| Key | FPGA | Game | What the hardware does |
|---|---|---|---|
| 1 | 0 | **Snake** | 24×12 board, ring-buffer body, collision checks, random food |
| 2 | 1 | **Lights Out** | 5×5 toggle logic; random puzzles that are always solvable |
| 3 | 2 | **Tic-Tac-Toe** | plays O: win > block > centre > corner (it can be beaten) |
| 4 | 3 | **Mastermind** | picks the secret code, scores black/white pegs |

## Play
Power the board, attach it to WSL (`usbipd attach --wsl --busid <busid> --auto-attach`), then:
```bash
cd arcade
./arcade.sh          # menu: 1-4 pick a game, q goes back / quits
./arcade.sh -test    # automatic hardware self-test of all four games
```
Startup loads the USB firmware and all four bitstreams (~1 s).

Controls: arrows/WASD everywhere; Snake steers, Lights Out uses space to press,
Tic-Tac-Toe uses 1-9 (`f` lets the FPGA start), Mastermind uses 1-6 + backspace,
`n` starts a new game.

## Build
```bash
./build.sh           # all four bitstreams in parallel + the Java host (~3 min)
./build.sh 0 2       # only Snake and Tic-Tac-Toe
```
Builds run in `~/ztex-build/arcade/<game>` (fast WSL disk). Results go to `bit/`.
The ISE project is generated from scratch by the script: same sources, generic `GAME=0..3`.

## How it works
The stock ZTEX `ucecho` FX2 firmware is reused unchanged (`lib/ucecho.ihx`). For every
byte the host sends, the FX2 writes it to port C and reads port B back. `hdl/arcade_top.vhd`
builds a protocol on top of that:

| Byte | Meaning |
|---|---|
| `0x00` | arm |
| `0x01`–`0x7F` | command. It fires once on a *stable* `0x00 → cmd` change, only while this FPGA's CS is high. The host repeats it 16× as padding. |
| `0x80 + n` | read register *n* (0 = sequence counter, 1 = game id `S`/`L`/`T`/`M`, rest per game; see each `hdl/game_*.vhd` header) |

The host checks that the sequence counter went up by one, so a lost command gets retried
instead of silently ignored. Randomness comes from a free-running xorshift32 sampled when you press keys.

## Files
- `hdl/`: VHDL (`arcade_top` + one entity per game) and `arcade.ucf` (pins from ucecho)
- `host/Arcade.java`: terminal UI and `-test` self-test (independent Java models of the games)
- `lib/`: ZTEX's `UCEcho.jar` (Java API + libusb wrapper) and `ucecho.ihx`. Not included: see `lib/README.md`
- `bit/`: built bitstreams

## Lesson learned
Bitstreams for this board **must** set *Unused IOB Pins = Float* (bitgen `-g UnusedPin:Pullnone`),
as all ZTEX examples do. ISE's default pull-down on four FPGAs hung the FX2 USB chip,
which then needed a power cycle.
