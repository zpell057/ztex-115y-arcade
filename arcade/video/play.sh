#!/bin/sh
# Play the FPGA-rendered Snake. The board must be powered and attached to WSL.
cd "$(dirname "$0")"
[ -f fw/videofw.ihx ] || { echo "Missing fw/videofw.ihx (not shipped): build it once with  ./build.sh none  (needs SDCC and ~/ztex-sdk)" >&2; exit 1; }
[ -f ../lib/UCEcho.jar ] && [ -f ../lib/ucecho.ihx ] || { echo "Missing ZTEX files in arcade/lib/ (not included in this repo): see arcade/lib/README.md" >&2; exit 1; }
[ -f host/Video.class ] || javac -nowarn -cp ../lib/UCEcho.jar -d host host/Video.java || exit 1
old=$(stty -g)
trap 'stty "$old"' EXIT INT TERM
stty -icanon -echo min 1 time 0
java -cp "../lib/UCEcho.jar:host" Video "$@"
