. /tmp/slot/board_slot.sh
park
:
echo "rate $(cat $ADC/in_voltage_sampling_frequency) gpio_adc=$(adcreg 0x800000BC)"
n0=$(dmesg | wc -l)
N=614400000
t0=$(now)
( iio_readdev -u local: -b 65536 -s $N cf-ad9361-lpc voltage0 voltage1 > /dev/null; echo "readdev rc=$?" > /tmp/slot/rd.rc ) &
sleep 1
for m in slot_lte slot_docsis slot_blank slot_docsis slot_lte slot_blank slot_lte slot_blank slot_docsis slot_lte; do
  a=$(now); r=$(/tmp/plm/plctl load $m); b=$(now)
  st=$(/tmp/plm/plctl status | sed 's/.*"last_partial_ms":\([0-9]*\).*/\1/')
  echo "$m: $r plctl_ms=$(awk -v a=$a -v b=$b "BEGIN{printf \"%.0f\", (b-a)*1000}") partial_ms=$st B8=$(id_b8) ROMID=$(rd 0x7C480004) SLOTID=$(rd 0x7C490010)"
  sleep 0.5
done
wait
t1=$(now)
cat /tmp/slot/rd.rc
awk -v a=$t0 -v b=$t1 -v n=$N 'BEGIN{printf "STREAM n=%d wall=%.3f s (expected %.3f s)\n", n, b-a, n/30.72e6}'
/tmp/plm/plctl status
echo ---dmesg; dmesg | tail -n +$((n0+1)) | sort | uniq -c
regs; rom
park
