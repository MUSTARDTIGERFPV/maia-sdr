# tezuka_slot board helpers (source me on the PlutoSky). Shell registers at 0x7C490000.
S=0x7C490000
dev() { for d in /sys/bus/iio/devices/iio:device*; do [ "$(cat $d/name)" = "$1" ] && echo $d; done; }
PHY=$(dev ad9361-phy); ADC=$(dev cf-ad9361-lpc); DAC=$(dev cf-ad9361-dds-core-lpc)
DBG=/sys/kernel/debug/iio
park() {
  echo -89.75 > $PHY/out_voltage0_hardwaregain
  echo 1 > $PHY/out_altvoltage1_TX_LO_powerdown
  echo "TX parked: gain $(cat $PHY/out_voltage0_hardwaregain) LO_pd $(cat $PHY/out_altvoltage1_TX_LO_powerdown)"
}
rd() { devmem $1 32; }
regs() {
  echo "CTRL=$(rd 0x7C490000) MAGIC=$(rd 0x7C490004) DEC=$(rd 0x7C490008) TO=$(rd 0x7C49000C) ID=$(rd 0x7C490010)" \
       "VER=$(rd 0x7C490014) STATUS=$(rd 0x7C490018) BUILD=$(rd 0x7C49001C)"
  echo "ADC_CNT=$(rd 0x7C490024):$(rd 0x7C490020) DAC_CNT=$(rd 0x7C49002C):$(rd 0x7C490028)"
}
rom() { echo "ROM MAGIC=$(rd 0x7C480000) ID=$(rd 0x7C480004) VER=$(rd 0x7C480008) SOCKET=$(rd 0x7C48000C) CAPS=$(rd 0x7C480010) BEAT=$(rd 0x7C480014)"; }
adcreg() { echo $1 > $DBG/$(basename $ADC)/direct_reg_access; cat $DBG/$(basename $ADC)/direct_reg_access; }
dacreg() { echo $1 > $DBG/$(basename $DAC)/direct_reg_access; cat $DBG/$(basename $DAC)/direct_reg_access; }
id_b8() { adcreg 0x800000B8; }
now() { date +%s.%N; }
# stream N samples of RX1 at the current rate from the local iiod-free path; prints wall time and rate
stream() {
  n=$1; t0=$(now)
  iio_readdev -u local: -b 65536 -s $n cf-ad9361-lpc voltage0 voltage1 > /dev/null; rc=$?
  t1=$(now)
  awk -v a=$t0 -v b=$t1 -v n=$n -v rc=$rc 'BEGIN{printf "STREAM n=%d rc=%d wall=%.3f s rate=%.3f MS/s\n", n, rc, b-a, n/(b-a)/1e6}'
}
