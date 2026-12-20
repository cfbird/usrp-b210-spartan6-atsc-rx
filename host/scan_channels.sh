#!/bin/sh
# Try every US RF channel with the FPGA receiver and report lock and packet errors.  Receive only.
#   ./scan_channels.sh [gain_dB] [seconds] [channels...]
cd "$(dirname "$0")"; G=${1:-36}; S=${2:-5}; [ $# -ge 2 ] && shift 2 || shift $#
[ $# -gt 0 ] || set -- $(seq 2 36)
for ch in "$@"; do
  if   [ $ch -le 4 ];  then mhz=$((57 + 6*(ch-2)))
  elif [ $ch -le 6 ];  then mhz=$((79 + 6*(ch-5)))
  elif [ $ch -le 13 ]; then mhz=$((177 + 6*(ch-7)))
  else mhz=$((473 + 6*(ch-14))); fi
  line=$(timeout -s INT 40 stdbuf -oL ./atsc_b210_rx --fpga ../build/usrp_b210_atsc.bin --freq ${mhz}e6 --gain $G --port 1235 --secs $S 2>&1 | grep 'fpga:' | tail -1)
  printf 'RF %2d  %3d MHz  %s\n' $ch $mhz "${line:-no status (run failed)}"
done
