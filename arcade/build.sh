#!/bin/bash
# Build the FPGA Arcade bitstreams (and the Java host program).
#   ./build.sh            all four games
#   ./build.sh 0 2        only snake and tic-tac-toe
# The selected games build in PARALLEL (ISE is single-threaded; ~1 GB RAM each).
# Builds run in ~/ztex-build/arcade/<game> (the WSL disk is much faster than a Windows drive under /mnt).
# Results are copied to ./bit/.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"
B="$HOME/ztex-build/arcade"
NAMES=(snake lights ttt mastermind)
GAMES=("$@"); [ ${#GAMES[@]} -eq 0 ] && GAMES=(0 1 2 3)

# host program (before the ISE environment: its old libstdc++ breaks the system Java)
javac -nowarn -cp "$SRC/lib/UCEcho.jar" -d "$SRC/host" "$SRC/host/Arcade.java"

set --   # settings64.sh would treat our arguments as its own
source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null
mkdir -p "$SRC/bit" "$B"

build_one() {     # $1 = game number; summary goes to $B/<name>.result
    local g=$1
    local n=${NAMES[$1]}
    local d="$B/$n"
    local start=$(date +%s)
    rm -rf "$d"; mkdir -p "$d"
    cp "$SRC"/hdl/*.vhd "$SRC"/hdl/*.ucf "$d/"
    cat > "$d/build.tcl" <<TCL
project new arcade.xise
project set family "Spartan6"
project set device "xc6slx150"
project set package "csg484"
project set speed "-2"
xfile add "arcade_top.vhd"
xfile add "game_snake.vhd"
xfile add "game_lights.vhd"
xfile add "game_ttt.vhd"
xfile add "game_mastermind.vhd"
xfile add "arcade.ucf"
project set top "rtl" "arcade_top"
project set "Generics, Parameters" "GAME=$g" -process "Synthesize - XST"
# Like the ZTEX examples: unused pins MUST float. Many of them are wired to the FX2, and
# ISE's default pull-downs (x4 FPGAs) hung the USB chip.
project set "Unused IOB Pins" "Float" -process "Generate Programming File"
project set "Enable BitStream Compression" "true" -process "Generate Programming File"
process run "Generate Programming File"
project close
TCL
    (cd "$d" && xtclsh build.tcl > build.log 2>&1) || true
    {
        echo "=== game $g ($n): $(( $(date +%s) - start )) s"
        if [ -f "$d/arcade_top.bit" ]; then
            grep -E "All constraints were met|timing errors" "$d/arcade_top.par" 2>/dev/null | head -1 | sed 's/^/    /'
            grep -hE "Number of occupied Slices" "$d/arcade_top.par" 2>/dev/null | head -1 | sed 's/^ */    /'
            cp "$d/arcade_top.bit" "$SRC/bit/$n.bit"
            echo "    -> bit/$n.bit"
        else
            echo "    BUILD FAILED. Log: $d/build.log"
            grep -E "ERROR" "$d/build.log" | head -20
        fi
    } > "$B/$n.result"
}

t0=$(date +%s)
echo "building games ${GAMES[*]} in parallel ..."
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
