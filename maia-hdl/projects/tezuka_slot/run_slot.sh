#!/bin/bash
# tezuka_slot build driver (plutoskyr2). Usage, from anywhere:
#   run_slot.sh synth          block design + static synthesis (slot as a black box) -> slot_out/static_synth.dcp
#   run_slot.sh modules        out-of-context synthesis of every module             -> slot_out/rm_<name>.dcp
#   run_slot.sh impl [rpb|rpa] static + lte, lock, docsis + blank, pr_verify, bitstreams -> slot_out/<pblock>/
#   run_slot.sh bins [rpb|rpa] fpga_manager images (.bit.bin) of everything in slot_out/<pblock>/
#   run_slot.sh all  [rpb|rpa] the four in order
set -e
source ${VIVADO_DIR:-/tools/Xilinx/Vivado/2023.2}/settings64.sh
cd "$(dirname "$(readlink -f "$0")")"
export PROJECT_NAME=plutoskyr2
mkdir -p slot_out
PB=${2:-rpb}
step() {
  case "$1" in
    synth)
      /usr/bin/time -f "SLOT-WALL synth %e s" vivado -mode batch -nojournal -log slot_out/synth.log \
        -source system_project.tcl ;;
    modules)
      /usr/bin/time -f "SLOT-WALL modules %e s" vivado -mode batch -nojournal -log slot_out/modules.log \
        -source dfx_modules.tcl ;;
    impl)
      mkdir -p slot_out/$PB
      SLOT_PBLOCK=$PB /usr/bin/time -f "SLOT-WALL impl $PB %e s" vivado -mode batch -nojournal \
        -log slot_out/$PB/impl.log -source dfx_impl.tcl ;;
    bins)
      cd slot_out/$PB
      for b in *.bit; do
        echo "all: { $b }" > ${b%.bit}.bif
        bootgen -image ${b%.bit}.bif -arch zynq -process_bitstream bin -w on > /dev/null
        rm -f ${b%.bit}.bif
        printf "%-40s %9d  %s\n" $b.bin $(stat -c %s $b.bin) $(sha256sum $b.bin | cut -c1-16)
      done
      cd ../.. ;;
    *) echo "usage: $0 synth|modules|impl|bins|all [rpb|rpa]"; exit 1 ;;
  esac
}
if [ "$1" = all ]; then
  for s in synth modules impl bins; do step $s; done
else
  step "$1"
fi
