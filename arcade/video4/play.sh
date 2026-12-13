#!/bin/sh
# Play the 4-game FPGA-rendered arcade (one game per FPGA). The board must be powered and attached
# to WSL. Options: -rec <file>, -test, -stress <seconds>  (see host/Video4.java)
cd "$(dirname "$0")"
[ -f fw/videofw4.ihx ] || { echo "Missing fw/videofw4.ihx (not shipped): build it once with  ./build.sh none  (needs SDCC and ~/ztex-sdk)" >&2; exit 1; }
[ -f ../lib/UCEcho.jar ] && [ -f ../lib/ucecho.ihx ] || { echo "Missing ZTEX files in arcade/lib/ (not included in this repo): see arcade/lib/README.md" >&2; exit 1; }
[ -f host/Video4.class ] || javac -nowarn -cp ../lib/UCEcho.jar -d host host/Video4.java || exit 1
old=$(stty -g 2>/dev/null)
[ -n "$old" ] && trap 'stty "$old"' EXIT INT TERM
[ -n "$old" ] && stty -icanon -echo min 1 time 0
java -cp "../lib/UCEcho.jar:host" Video4 "$@"
