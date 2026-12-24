#!/bin/bash
# build_module.sh MODULE_DIR [OUT_DIR]: build a slot module against the released shell.
# Result: OUT_DIR/slot_NAME/ with the partial bitstream and its manifest, ready for /boot/plmods on the board.
# Fails, and writes no library item, if timing is not met or pr_verify finds the module incompatible with the shell.
set -e
. "$(dirname "${BASH_SOURCE[0]}")/env.sh" "$1"
OUT=${2:-$MOD/build}; mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
for f in static_routed.dcp top_blank_routed.dcp; do
  [ -f "$SHELL_DIR/$f" ] || { echo "$SHELL_DIR/$f is missing: run fetch_shell.sh"; exit 1; }
done
ITEM=slot_$NAME
rm -rf "$OUT/$ITEM"
printf '%s\n' "${RTL[@]}" > "$OUT/rtl.txt"
cd "$OUT"
echo "building $ITEM, log in $OUT/build.log"
vivado -mode batch -nojournal -log build.log -source "$KIT/build_module.tcl" \
  -tclargs "$PROJECTS/common/slot" "$SHELL_DIR" "$OUT" "$MOD" "$VID" > /dev/null || { grep -E "^ERROR|^SLOT-" build.log | tail -20; exit 1; }
grep -E "^SLOT-(TIME|RESULT)" build.log
grep -qi "compatible" pr_verify.rpt && ! grep -qiE "incompatible|not compatible" pr_verify.rpt || { echo "pr_verify failed, see pr_verify.rpt"; exit 1; }
echo "all: { top_pblock_slot_partial.bit }" > partial.bif
bootgen -image partial.bif -arch zynq -process_bitstream bin -w on > bootgen.log
mkdir "$ITEM"
cp top_pblock_slot_partial.bit.bin "$ITEM/$ITEM.bit.bin"
echo "name=$ITEM kind=module shell=slot modules=$PROVIDES file=$ITEM.bit.bin id_reg=0x7C480004 id=$ID" > "$ITEM/manifest"
SUM=$(sha256sum "$ITEM/$ITEM.bit.bin" | cut -d' ' -f1)
{ echo "shell: slot-shell-v1 (build stamp $(cat "$SHELL_DIR/build_stamp.txt"))"
  echo "source: $(git -C "$MOD" describe --always --dirty 2>/dev/null || echo unversioned)"
  cat results.txt; echo "sha256: $SUM"; } > "$ITEM/PROVENANCE"
ls -l "$ITEM"; cat "$ITEM/manifest" "$ITEM/PROVENANCE"
