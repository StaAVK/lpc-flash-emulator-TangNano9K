#!/bin/bash
# sim.sh - run a testbench in Icarus Verilog, from Git Bash on Windows.
# Usage: fpga/sim/sim.sh <testbench> [+name=value]       Exit code 0 = passed.
# Environment: IVERILOG_DIR = Icarus Verilog folder, the one with bin (default: found in PATH, C:/msys64 or C:/iverilog)
#              GOWIN_DIR    = Gowin EDA folder (default: found in C:/Gowin), for the models of the FPGA primitives
set -e
TB=$1; ARG=$2
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ -f "$ROOT/sim/$TB.sv" ] || { echo "usage: sim.sh <testbench> [+name=value]"; exit 2; }

if [ -n "$IVERILOG_DIR" ]; then IV="$(cygpath -u "$IVERILOG_DIR")/bin"
elif command -v iverilog > /dev/null; then IV=$(dirname "$(command -v iverilog)")
elif [ -f /c/msys64/ucrt64/bin/iverilog.exe ]; then IV=/c/msys64/ucrt64/bin
else IV=/c/iverilog/bin; fi
[ -f "$IV/iverilog.exe" ] || { echo "Icarus Verilog not found in $IV: set IVERILOG_DIR"; exit 2; }
# First in PATH: otherwise its programs load the C++ library of Git for Windows, and crash
export PATH="$IV:$PATH"

GOW=$(cygpath -u "${GOWIN_DIR:-$(ls -d C:/Gowin/Gowin_* 2>/dev/null | tail -1)}")
PRIM="$GOW/IDE/simlib/gw1n/prim_sim.v"
[ -f "$PRIM" ] || { echo "Gowin EDA not found in $GOW: set GOWIN_DIR"; exit 2; }

W="$ROOT/build/sim_$TB${ARG:+_${ARG//[^a-zA-Z0-9]/_}}"
rm -rf "$W"; mkdir -p "$W"; cd "$W"
iverilog -g2012 -s "$TB" -o tb.vvp "$(cygpath -m "$PRIM")" \
    ../../src/*.sv ../../diag/*.sv ../../sim/*_model.sv "../../sim/$TB.sv" > compile.txt 2>&1 || { cat compile.txt; exit 1; }
vvp -n tb.vvp $ARG > run.txt 2>&1 || { tail -40 run.txt; echo "the simulator has failed"; exit 1; }
grep -v '\$finish called' run.txt | tail -40
grep -q PASS run.txt && ! grep -qiE "FAIL|error:" run.txt
