#!/bin/sh
# Play the FPGA Arcade. The board must be powered and attached to WSL (usbipd attach).
cd "$(dirname "$0")"
[ -f lib/UCEcho.jar ] && [ -f lib/ucecho.ihx ] || { echo "Missing ZTEX files in arcade/lib/ (not included in this repo): see arcade/lib/README.md" >&2; exit 1; }
[ -f host/Arcade.class ] || javac -nowarn -cp lib/UCEcho.jar -d host host/Arcade.java || exit 1
old=$(stty -g)
trap 'stty "$old"' EXIT INT TERM
stty -icanon -echo min 1 time 0
java -cp "lib/UCEcho.jar:host" Arcade "$@"
