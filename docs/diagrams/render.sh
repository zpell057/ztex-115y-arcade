#!/bin/sh
# Render every diagram in this folder to PNG (same name). Needs plantuml + graphviz:
#   sudo apt install plantuml
cd "$(dirname "$0")"
plantuml -tpng -charset UTF-8 [0-9]*.puml
