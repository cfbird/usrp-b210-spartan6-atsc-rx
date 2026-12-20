#!/bin/bash
# Build the B210 image with the ATSC receiver.   fpga/b210/build.sh [uhd_tree]
# The tree is a clean UHD v4.9.0.1 checkout (created if missing).  Result: <project>/build/usrp_b210_atsc.bin
# It never touches the stock images; load it by passing fpga=<that file> to UHD.
set -e
P=$(realpath "$(dirname "$0")/../.."); T=$(realpath -m "${1:-$HOME/uhd_b210_atsc}"); set --
if [ ! -d "$T" ]; then
  git clone -q --depth 1 --branch v4.9.0.1 --filter=blob:none --sparse https://github.com/EttusResearch/uhd.git "$T"
  git -C "$T" sparse-checkout set fpga host/lib/usrp/b200
fi
D=$T/fpga/usrp3/top/b200
git -C "$T" checkout -q -- fpga && git -C "$T" apply "$P/fpga/b210/uhd-v4.9.0.1.patch"
rm -rf "$D/atsc"; mkdir -p "$D/atsc"
cp "$P"/rtl/*.v "$P"/rtl/*.vh "$P"/fpga/b210/*.v "$D/atsc/"
# add our sources and include directory to the B200 makefile
sed -i 's|^\$(COREGEN_DSP_SRCS)$|$(COREGEN_DSP_SRCS) \\\n$(abspath $(wildcard atsc/*.v))|' "$D/Makefile.b200.inc"
sed -i 's|"-loop_iteration_limit 16385"|"-loop_iteration_limit 16385 -vlgincdir {'"$D"'/atsc}"|' "$D/Makefile.b200.inc"
source "${XILINX_SETTINGS:-$HOME/Xilinx/14.7/ISE_DS/settings64.sh}" >/dev/null
[ -f "$HOME/compat_lib/libflexlm_eth0_fix.so" ] && export LD_PRELOAD="$HOME/compat_lib/libflexlm_eth0_fix.so"   # optional FlexLM shim
[ -f "$HOME/.Xilinx/Xilinx.lic" ] && export XILINXD_LICENSE_FILE="$HOME/.Xilinx/Xilinx.lic"
make -C "$D" B210
mkdir -p "$P/build"
rm -f "$P"/build/usrp_b210_atsc.*
cp "$D"/build/usrp_b210_fpga.bin "$P/build/usrp_b210_atsc.bin"
for x in rpt twr syr; do cp "$D/build/usrp_b210_fpga.$x" "$P/build/usrp_b210_atsc.$x" 2>/dev/null || true; done
# a bitstream that misses timing must never look like a success
if ! grep -q "All constraints were met" "$P/build/usrp_b210_atsc.twr"; then
    mv "$P/build/usrp_b210_atsc.bin" "$P/build/usrp_b210_atsc.TIMING_FAILED.bin"
    grep -E "Timing errors:|constraints? not met" "$P/build/usrp_b210_atsc.twr" | tail -3
    exit 1
fi
echo "timing met: $P/build/usrp_b210_atsc.bin"
