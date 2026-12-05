# RX-side tests on the running image (shell + blank): stream timing, /8 decimator, cs8, TX DMA digital loopback.
. /tmp/slot/board_slot.sh
D=$DBG/$(basename $PHY)
park
setrate() { echo $1 > $PHY/in_voltage_sampling_frequency; echo "rate $(cat $PHY/in_voltage_sampling_frequency) gpio_adc=$(adcreg 0x800000BC) fir=$(cat $PHY/in_voltage_filter_fir_en)"; }
bist() { echo "$1" > $D/bist_tone; }
# writes /tmp/slot/NAME.bin; copy back and run analyze.py NAME.bin FS cs16|cs8
cap() { iio_readdev -u local: -b 65536 -s $2 cf-ad9361-lpc $3 > /tmp/slot/$1.bin; echo "CAP $1 rc=$? bytes=$(wc -c < /tmp/slot/$1.bin)"; }

echo "== stream 30.72 MS/s, 10 s"
setrate 30720000
stream 307200000
echo "== stream 30.72 MS/s, 2 s, cs8 (voltage0 only)"
t0=$(now); iio_readdev -u local: -b 65536 -s 61440000 cf-ad9361-lpc voltage0 > /dev/null; rc=$?; t1=$(now)
awk -v a=$t0 -v b=$t1 -v rc=$rc 'BEGIN{printf "STREAM cs8 n=61440000 rc=%d wall=%.3f s\n", rc, b-a}'

echo "== BIST tone, 30.72 MS/s, 16-bit and cs8"
bist "2 960000 6 0"
cap bist_3072_cs16 65536 "voltage0 voltage1"
cap bist_3072_cs8 65536 "voltage0"
echo "== /8 decimator: 0.5 MS/s vs 4 MS/s, same tone"
echo 0 > $PHY/in_voltage_filter_fir_en; echo 0 > $PHY/out_voltage_filter_fir_en
setrate 4000000
bist "2 125000 6 0"
cap bist_4000_cs16 65536 "voltage0 voltage1"
echo 4000000 > $ADC/in_voltage_sampling_frequency   # the /8 rate is offered by the ADC device, FIR off
echo 500000 > $ADC/in_voltage_sampling_frequency
echo "adc rate $(cat $ADC/in_voltage_sampling_frequency) gpio_adc=$(adcreg 0x800000BC)"
bist "2 125000 6 0"
cap bist_500_cs16 32768 "voltage0 voltage1"
bist "0 0 0 0"
echo 4000000 > $ADC/in_voltage_sampling_frequency
echo "== TX DMA, digital loopback, 30.72 MS/s, LO powered down"
setrate 30720000
park
echo 1 > $D/loopback
iio_writedev -u local: -c -b 4096 -s 4096 cf-ad9361-dds-core-lpc voltage0 voltage1 < /tmp/slot/tone_1m92.bin &
wp=$!
sleep 1
cap txloop_3072 65536 "voltage0 voltage1"
kill $wp; wait $wp 2>/dev/null
echo 0 > $D/loopback
park
regs
