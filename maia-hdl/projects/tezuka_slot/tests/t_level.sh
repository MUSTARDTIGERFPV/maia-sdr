# /8 vs full-rate level: the same BIST tone at 30.72 MS/s, 4 MS/s and 0.5 MS/s (decimator). Analyze with analyze.py.
. /tmp/slot/board_slot.sh
D=$DBG/$(basename $PHY)
park
cap() { iio_readdev -u local: -b 16384 -s $2 cf-ad9361-lpc voltage0 voltage1 > /tmp/slot/$1.bin; echo "CAP $1 rc=$? phy=$(cat $PHY/in_voltage_sampling_frequency) adc=$(cat $ADC/in_voltage_sampling_frequency) gpio_adc=$(adcreg 0x800000BC)"; }
setr() { echo $1 > $PHY/in_voltage_sampling_frequency; echo $2 > $ADC/in_voltage_sampling_frequency; }
setr 30720000 30720000; echo "2 960000 6 0" > $D/bist_tone; cap lvl_30720 65536
setr 4000000 4000000;   echo "2 125000 6 0" > $D/bist_tone; cap lvl_4000 65536
setr 4000000 500000;    echo "2 125000 6 0" > $D/bist_tone; cap lvl_500 32768
echo "0 0 0 0" > $D/bist_tone
setr 4000000 4000000; setr 30720000 30720000
echo "end phy=$(cat $PHY/in_voltage_sampling_frequency) adc=$(cat $ADC/in_voltage_sampling_frequency) gpio_adc=$(adcreg 0x800000BC)"
