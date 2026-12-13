#!/bin/bash
# Build the 4-game FPGA-rendered arcade: firmware (SDCC) + host (javac) + bitstreams (ISE).
#   ./build.sh            everything, all four bitstreams in parallel (~3 min)
#   ./build.sh 1 3        firmware + host + only the Lights Out and Mastermind bitstreams
#   ./build.sh none       firmware + host only
# Builds run in ~/ztex-build/video4/ (the WSL disk is much faster than a Windows drive under /mnt). Results: fw/, host/, bit/.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
B="$HOME/ztex-build/video4"
NAMES=(snake lights ttt mastermind)
GAMES=("$@"); [ ${#GAMES[@]} -eq 0 ] && GAMES=(0 1 2 3)
[ "${GAMES[0]}" = none ] && GAMES=()
mkdir -p "$B/fw" "$SRC/bit"

# firmware (SDK path must not contain spaces -> ~/ztex-sdk symlink)
cp "$SRC/fw/videofw4.c" "$B/fw/"
(cd "$B/fw" && ~/ztex-sdk/bin/bmpsdcc.sh videofw4.c "-I $HOME/ztex-sdk/fx2" > build.log 2>&1) || { cat "$B/fw/build.log"; exit 1; }
if grep -qi warning "$B/fw/build.log"; then grep -i warning "$B/fw/build.log"; fi
cp "$B/fw/videofw4.ihx" "$SRC/fw/"
echo "firmware: fw/videofw4.ihx"

# host program (before the ISE environment, whose libstdc++ breaks the JVM)
javac -nowarn -cp "$SRC/../lib/UCEcho.jar" -d "$SRC/host" "$SRC/host/Video4.java"
echo "host: host/Video4.class"
[ ${#GAMES[@]} -eq 0 ] && exit 0

set --   # settings64.sh would treat our arguments as its own
source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null

build_one() {     # $1 = game number; summary goes to $B/<name>.result
    local g=$1 n=${NAMES[$1]}
    local d="$B/$n"
    local start=$(date +%s)
    rm -rf "$d"; mkdir -p "$d"
    cp "$SRC"/hdl/*.vhd "$SRC"/hdl/video4.ucf "$SRC"/../hdl/game_*.vhd "$d/"
    cat > "$d/build.tcl" <<TCL
project new video4.xise
project set family "Spartan6"
project set device "xc6slx150"
project set package "csg484"
project set speed "-2"
xfile add "vid_pkg.vhd"
xfile add "vid_core.vhd"
xfile add "game_snake.vhd"
xfile add "game_lights.vhd"
xfile add "game_ttt.vhd"
xfile add "game_mastermind.vhd"
xfile add "vg_snake.vhd"
xfile add "vg_lights.vhd"
xfile add "vg_ttt.vhd"
xfile add "vg_mastermind.vhd"
xfile add "video4_top.vhd"
xfile add "video4.ucf"
project set top "rtl" "video4_top"
project set "Generics, Parameters" "GAME=$g" -process "Synthesize - XST"
# Unused pins MUST float (many are wired to the FX2; ISE's default pull-downs hung it).
project set "Unused IOB Pins" "Float" -process "Generate Programming File"
project set "Enable BitStream Compression" "true" -process "Generate Programming File"
process run "Generate Programming File"
project close
TCL
    (cd "$d" && xtclsh build.tcl > build.log 2>&1) || true
    {
        echo "=== game $g ($n): $(( $(date +%s) - start )) s"
        if [ -f "$d/video4_top.bit" ]; then
            grep -E "All constraints were met|timing errors" "$d/video4_top.par" 2>/dev/null | head -1 | sed 's/^/    /'
            grep -hE "Number of occupied Slices" "$d/video4_top.par" 2>/dev/null | head -1 | sed 's/^ */    /'
            cp "$d/video4_top.bit" "$SRC/bit/$n.bit"
            echo "    -> bit/$n.bit"
        else
            echo "    BUILD FAILED. Log: $d/build.log"
            grep -E "ERROR" "$d/build.log" | head -20
        fi
    } > "$B/$n.result"
}

t0=$(date +%s)
echo "building bitstreams ${GAMES[*]} in parallel ..."
for g in "${GAMES[@]}"; do
    build_one "$g" &
done
wait
fail=0
for g in "${GAMES[@]}"; do
    cat "$B/${NAMES[$g]}.result"
    if grep -q "BUILD FAILED" "$B/${NAMES[$g]}.result"; then fail=1; fi
done
echo "total: $(( $(date +%s) - t0 )) s"
exit $fail
