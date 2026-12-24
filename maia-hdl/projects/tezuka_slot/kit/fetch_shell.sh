#!/bin/bash
# fetch_shell.sh: download the routed checkpoints of the released slot shell (about 35 MB) into ./shell and check them.
# A partial bitstream only works on the exact routed shell it was built against, so use these, not your own rebuild,
# for modules that go on the stock slot_shell.bit.bin in tezuka_fw. You need your own Vivado license to use them.
set -e
TAG=slot-shell-v1
D=${SHELL_DIR:-$(cd "$(dirname "$0")" && pwd)/shell}
mkdir -p "$D"; cd "$D"
for f in SHA256SUMS static_routed.dcp top_blank_routed.dcp build_stamp.txt; do
  curl -fL --retry 3 -o "$f" "https://github.com/MUSTARDTIGERFPV/maia-sdr/releases/download/$TAG/$f"
done
sha256sum -c SHA256SUMS
