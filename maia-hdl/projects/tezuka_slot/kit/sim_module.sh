#!/bin/bash
# sim_module.sh MODULE_DIR: simulate a module with xsim. Two runs: the real shell with the module in its slot
# (common/slot/sim/slot_shell_tb.v), then the module's own testbench if it has one (tb*.v, top module `tb`).
set -e
. "$(dirname "${BASH_SOURCE[0]}")/env.sh" "$1"
S=$PROJECTS/common/slot
X=$XILINX_VIVADO/data/ip/xpm
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
D=(-d "SLOT_MODULE_ID=$VID" -d "EXP_ID=$VID" -d "EXP_TO=32'd0" -d "EXP_IDREG=$VID" -d "EXP_B8=$VID" -d "EXP_STATUS=${SIM_STATUS:-0}")
run() ( # NAME TOP FILES... in a subshell: the two runs are independent and go in parallel
  name=$1; top=$2; shift 2
  mkdir "$W/$name"; cd "$W/$name"
  cp "$MOD"/*.mem "$MOD"/*.hex . 2>/dev/null || true
  xvlog -sv "$X/xpm_cdc/hdl/xpm_cdc.sv" "$X/xpm_memory/hdl/xpm_memory.sv" "$X/xpm_fifo/hdl/xpm_fifo.sv" > /dev/null
  xvlog -sv -i "$S" -i "$S/sim" -i "$MOD" "${D[@]}" "$@" "$XILINX_VIVADO/data/verilog/src/glbl.v" > xvlog.out || { grep ERROR xvlog.out; exit 1; }
  xelab -debug off -L unisims_ver -L xpm "$top" glbl -s tb > elab.out 2>&1 || { grep ERROR elab.out; exit 1; }
  xsim tb -R > sim.out
  grep -E "ok |FAIL|DONE|Fatal|ERROR" sim.out || true
  grep -q "DONE errors=0" sim.out && ! grep -qE "FAIL|Fatal|ERROR" sim.out
)
run shell slot_shell_tb "${RTL[@]}" "$S/slot_shell.v" "$S/slot_id_rom.v" "$S/sim/slot_shell_tb.v" > "$W/shell.txt" 2>&1 & P1=$!
P2=
if [ ${#TB[@]} -gt 0 ]; then run own tb "${RTL[@]}" "${TB[@]}" > "$W/own.txt" 2>&1 & P2=$!; fi
bad=0
wait $P1 || bad=1
echo "=== $NAME in the shell"; cat "$W/shell.txt"
if [ -n "$P2" ]; then wait $P2 || bad=1; echo "=== $NAME testbench"; cat "$W/own.txt"; fi
[ $bad = 0 ] && echo "PASS" || { echo "FAIL"; exit 1; }
