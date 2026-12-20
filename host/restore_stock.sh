#!/bin/sh
# Put the B210 back on the stock FPGA image.  Nothing is flashed: the B210 loads its FPGA over USB, and UHD
# reloads whenever the requested file differs from what is running.  Unplugging the radio also clears it.
set -e; cd "$(dirname "$0")/.."
STOCK=stock/usrp_b210_fpga.ettus-gc37b318.bin
[ -f "$STOCK" ] || STOCK="${UHD_IMAGES_DIR:-/usr/share/uhd/images}/usrp_b210_fpga.bin"
[ -f stock/SHA256SUMS ] && (cd stock && sha256sum -c --quiet SHA256SUMS)
echo "loading $STOCK"
if ! out=$(uhd_usrp_probe --args "type=b200,fpga=$(realpath "$STOCK")" 2>&1); then echo "$out"; echo "RESTORE FAILED"; exit 1; fi
echo "$out" | grep -E 'Loading|FW Version|FPGA Version'; echo "stock image loaded"
