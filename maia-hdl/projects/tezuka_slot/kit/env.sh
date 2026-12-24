# Shared by the kit scripts: paths, Vivado and the module's settings. Source it with the module directory as $1.
KIT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
PROJECTS=$(cd "$KIT/../.." && pwd)
SHELL_DIR=${SHELL_DIR:-$KIT/shell}                      # the released shell checkpoints (fetch_shell.sh)
VIVADO_DIR=${VIVADO_DIR:-/tools/Xilinx/Vivado/2023.2}
MOD=$(cd "${1:?usage: $0 MODULE_DIR}" && pwd)
[ -f "$MOD/module.conf" ] || { echo "$MOD/module.conf is missing"; exit 1; }
. "$MOD/module.conf"
[[ $NAME =~ ^[a-z0-9_]{1,24}$ ]] || { echo "NAME must be 1-24 of a-z 0-9 _"; exit 1; }
[[ $ID =~ ^0x[0-9A-Fa-f]{1,8}$ && $((ID)) -ne 0 ]] || { echo "ID must be a non-zero 32-bit hex number"; exit 1; }
[ -f "$VIVADO_DIR/settings64.sh" ] || { echo "No Vivado in $VIVADO_DIR (set VIVADO_DIR)"; exit 1; }
. "$VIVADO_DIR/settings64.sh"
VID="32'h${ID#0x}"
# RTL = every .v/.sv in the module directory except testbenches (tb*)
shopt -s nullglob
RTL=(); TB=()
for f in "$MOD"/*.v "$MOD"/*.sv; do case ${f##*/} in tb*) TB+=("$f") ;; *) RTL+=("$f") ;; esac; done
[ ${#RTL[@]} -gt 0 ] || { echo "no .v/.sv files in $MOD"; exit 1; }
