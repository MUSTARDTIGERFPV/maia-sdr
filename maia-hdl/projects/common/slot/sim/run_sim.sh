set -e
source /tools/Xilinx/Vivado/2023.2/settings64.sh >/dev/null
SP=$(cd "$(dirname "$0")" && pwd)
P=/opt/build/maia-slot/maia-hdl/projects
X=$XILINX_VIVADO/data/ip/xpm
run() {
  name=$1; shift
  rm -rf /opt/build/slotsim/$name; mkdir -p /opt/build/slotsim/$name; cd /opt/build/slotsim/$name
  cp $SP/slot_shell_tb.v $SP/slot_tb_rpwires.vh $SP/slot_tb_rpinst.vh .
  sed -i 's/\r$//' *.v *.vh
  xvlog -sv $X/xpm_cdc/hdl/xpm_cdc.sv $X/xpm_memory/hdl/xpm_memory.sv $X/xpm_fifo/hdl/xpm_fifo.sv > /dev/null
  xvlog -i $P/common/slot -i . "$@" $P/common/slot/slot_shell.v $P/common/slot/slot_id_rom.v slot_shell_tb.v $XILINX_VIVADO/data/verilog/src/glbl.v | grep -E "ERROR|WARNING" || true
  xelab -debug off -L unisims_ver -L xpm slot_shell_tb glbl -s tb > elab.log 2>&1 || { grep -E "ERROR" elab.log; exit 1; }
  xsim tb -R | grep -E "ok |FAIL|DONE|adc_cnt|RX DMA|Fatal|ERROR"
}
echo "=== blank"
run blank -d "EXP_ID=32'h0" -d "EXP_TO=32'd2" -d "EXP_IDREG=32'h0" -d "EXP_B8=32'h534C4F54" -d "EXP_STATUS=0" $P/common/slot/modules/rm_blank.v
echo "=== docsis"
run docsis -d "EXP_ID=32'hD0C51501" -d "EXP_TO=32'd0" -d "EXP_IDREG=32'hD0C51501" -d "EXP_B8=32'hD0C51501" -d "EXP_STATUS=3" $P/common/slot/modules/rm_docsis.v $P/common/j83b_mod.v $P/common/j83b_rom.v $P/common/us_capture.v
