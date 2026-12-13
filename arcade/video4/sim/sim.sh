#!/bin/bash
# ./sim.sh <game 0-3> "<keys>"   -> out_<game>.txt, then frames.py on it
set -e
cd "$(dirname "$0")"
G=$1; K=$2
W="$HOME/ztex-build/video4-sim/g$G"; rm -rf "$W"; mkdir -p "$W"
cp ../hdl/*.vhd ../../hdl/game_*.vhd tb_video4.vhd "$W/"
set --
source /opt/Xilinx/14.7/ISE_DS/settings64.sh >/dev/null
cd "$W"
cat > prj.prj <<P
vhdl work vid_pkg.vhd
vhdl work game_snake.vhd
vhdl work game_lights.vhd
vhdl work game_ttt.vhd
vhdl work game_mastermind.vhd
vhdl work vid_core.vhd
vhdl work vg_snake.vhd
vhdl work vg_lights.vhd
vhdl work vg_ttt.vhd
vhdl work vg_mastermind.vhd
vhdl work video4_top.vhd
vhdl work tb_video4.vhd
P
fuse -incremental -prj prj.prj -top work.tb_video4 -generic_top "GAME=$G" -generic_top "KEYS=$K" -o tb.exe > fuse.log 2>&1 || { grep -E "ERROR|WARNING:HDLCompiler" fuse.log | head -30; exit 1; }
echo "run all" > run.tcl; echo "quit" >> run.tcl
./tb.exe -tclbatch run.tcl > run.log 2>&1 || { tail -20 run.log; exit 1; }
grep -iE "error|failure" run.log | head -5 || true
cp out.txt "$OLDPWD/out_$G.txt" 2>/dev/null || cp out.txt "$(dirname "$0")/out_$G.txt"
