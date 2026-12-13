#!/bin/bash
# Build the FPGA-rendered Snake: firmware (SDCC) + bitstream (ISE) + host program.
#   ./build.sh        everything
#   ./build.sh none   firmware + host only (no ISE needed)
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
B="$HOME/ztex-build/video"
rm -rf "$B"; mkdir -p "$B/fw" "$B/fpga"

# firmware (SDK path must not contain spaces -> ~/ztex-sdk symlink)
cp "$SRC/fw/videofw.c" "$B/fw/"
(cd "$B/fw" && ~/ztex-sdk/bin/bmpsdcc.sh videofw.c "-I $HOME/ztex-sdk/fx2" > build.log 2>&1) || { cat "$B/fw/build.log"; exit 1; }
cp "$B/fw/videofw.ihx" "$SRC/fw/"
echo "firmware: fw/videofw.ihx"

# host program (before the ISE environment, whose libstdc++ breaks the JVM)
javac -nowarn -cp "$SRC/../lib/UCEcho.jar" -d "$SRC/host" "$SRC/host/Video.java"
echo "host: host/Video.class"
[ "$1" = none ] && exit 0   # ./build.sh none = firmware + host only

# bitstream
set --
source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null
cp "$SRC/hdl/video_top.vhd" "$SRC/hdl/video.ucf" "$SRC/../hdl/game_snake.vhd" "$B/fpga/"
cat > "$B/fpga/build.tcl" <<TCL
project new video.xise
project set family "Spartan6"
project set device "xc6slx150"
project set package "csg484"
project set speed "-2"
xfile add "video_top.vhd"
xfile add "game_snake.vhd"
xfile add "video.ucf"
project set top "rtl" "video_top"
project set "Unused IOB Pins" "Float" -process "Generate Programming File"
project set "Enable BitStream Compression" "true" -process "Generate Programming File"
process run "Generate Programming File"
project close
TCL
start=$(date +%s)
(cd "$B/fpga" && xtclsh build.tcl > build.log 2>&1) || true
grep -E '^Process ".*" (completed successfully|failed)' "$B/fpga/build.log" || true
if [ ! -f "$B/fpga/video_top.bit" ]; then
    echo "BITSTREAM BUILD FAILED. Log: $B/fpga/build.log"; grep -E "ERROR" "$B/fpga/build.log" | head -20; exit 1
fi
grep -E "All constraints were met|timing errors" "$B/fpga/video_top.par" | head -1
grep -hE "Number of occupied Slices" "$B/fpga/video_top.par" | head -1
mkdir -p "$SRC/bit"; cp "$B/fpga/video_top.bit" "$SRC/bit/snake-video.bit"
echo "bitstream: bit/snake-video.bit ($(( $(date +%s) - start )) s)"
