/* docsis_loopback: the DOCSIS slot module on a PlutoSky, digital only.
 *
 * TX parked (-89.75 dB, TX LO powered down) and the AD9361 in digital loopback (TX samples return to RX inside the
 * chip). DAC GPIO bit 11 on, RUN, a few upstream capture windows; then the RX records are parsed
 * (plutosky-cmts docs/fpga_interface.md): STATUS records must arrive every STATUS_PERIOD with the null-packet
 * underrun count growing at the 256-QAM packet rate, and the windows must come back as SAMPLES records carrying the
 * looped-back 256-QAM signal (non-zero power).
 *
 * usage: docsis_loopback URI [SECONDS]
 */
#include <iio.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FS 21442148LL
static struct iio_context *ctx;
static struct iio_device *phy, *txd, *rxd;

static void die(const char *m) { fprintf(stderr, "docsis_loopback: %s\n", m); exit(1); }
static uint32_t rreg(struct iio_device *d, uint32_t a)
{
  uint32_t v = 0;
  if (iio_device_reg_read(d, a, &v)) die("reg read");
  return v;
}
static void park(void)
{
  struct iio_channel *o = iio_device_find_channel(phy, "voltage0", true);
  struct iio_channel *lo = iio_device_find_channel(phy, "altvoltage1", true);
  if (!o || !lo) die("phy channels");
  iio_channel_attr_write(o, "hardwaregain", "-89.75");
  iio_channel_attr_write(lo, "powerdown", "1");
  char b[32] = "";
  iio_channel_attr_read(lo, "powerdown", b, sizeof b);
  if (b[0] != '1') die("TX LO is not powered down");
}
static void gpio(uint32_t set, uint32_t clr)
{
  uint32_t v = rreg(txd, 0x80000000u | 0xBC);
  iio_device_reg_write(txd, 0x80000000u | 0xBC, (v & ~clr) | set);
}

int main(int argc, char **argv)
{
  const char *uri = argc > 1 ? argv[1] : "ip:192.168.150.17";
  double secs = argc > 2 ? atof(argv[2]) : 2.0;
  ctx = iio_create_context_from_uri(uri);
  if (!ctx) die("no context");
  iio_context_set_timeout(ctx, 5000);
  phy = iio_context_find_device(ctx, "ad9361-phy");
  txd = iio_context_find_device(ctx, "cf-ad9361-dds-core-lpc");
  rxd = iio_context_find_device(ctx, "cf-ad9361-lpc");
  if (!phy || !txd || !rxd) die("devices");

  park();
  uint32_t id = rreg(rxd, 0x800000B8);
  printf("ID 0x%08x\n", id);
  if (id != 0xD0C51501) die("not the DOCSIS module");

  struct iio_channel *rxc = iio_device_find_channel(phy, "voltage0", false);
  char rate[32];
  snprintf(rate, sizeof rate, "%lld", FS);
  iio_channel_attr_write(rxc, "sampling_frequency", rate);
  iio_device_debug_attr_write(phy, "loopback", "1");
  park();

  for (int i = 0; i < 4; i++) {
    struct iio_channel *c = iio_device_get_channel(txd, i);
    if (iio_channel_is_scan_element(c)) iio_channel_disable(c);
    c = iio_device_get_channel(rxd, i);
    if (c && iio_channel_is_scan_element(c)) iio_channel_disable(c);
  }
  iio_channel_enable(iio_device_find_channel(txd, "voltage0", true));
  iio_channel_enable(iio_device_find_channel(txd, "voltage1", true));
  iio_channel_enable(iio_device_find_channel(rxd, "voltage0", false));
  iio_channel_enable(iio_device_find_channel(rxd, "voltage1", false));

  gpio(0, 0xF00);
  gpio(0x800, 0);

  const size_t rx_smp = 8192; /* 32 KB */
  struct iio_buffer *rb = iio_device_create_buffer(rxd, rx_smp, false);
  struct iio_buffer *tb = iio_device_create_buffer(txd, 8192, false);
  if (!rb || !tb) die("buffers");

  /* commands: RUN, then windows of 1 ms every 25 ms starting 20 ms after RUN (10.24 MHz ticks) */
  uint32_t *w = iio_buffer_start(tb);
  size_t n = 0, nwin = 16;
  memset(w, 0, 8192 * 4);
  w[n++] = 0x11u << 24 | 7u << 16; w[n++] = 21;   /* CFG RX_FILL: a fill beat per ~1 us without records */
  w[n++] = 0x12u << 24; w[n++] = 0;
  for (uint32_t k = 0; k < nwin; k++) {
    w[n++] = 0x13u << 24 | (k + 1);
    w[n++] = 204800 + k * 256000;
    w[n++] = 10240;
    w[n++] = 0;
  }
  if (iio_buffer_push(tb) < 0) die("tx push");

  uint64_t beats = 0, nstat = 0, nsamp_rec = 0, nsamp = 0, bad = 0, zero = 0;
  double pw = 0;
  uint32_t first_under = 0, last_under = 0, last_sent = 0, wins_seen = 0, last_ts = 0;
  int have_under = 0;
  uint64_t want = (uint64_t)(secs * 30e6 / 4); /* enough RX buffers for ~secs at the record rate */
  (void)want;
  int nbuf = (int)(secs * 100) + 1;
  uint64_t carry[512];
  size_t cn = 0;
  for (int b = 0; b < nbuf; b++) {
    ssize_t rr = iio_buffer_refill(rb);
    if (rr < 0) { fprintf(stderr, "rx refill %zd after %d buffers\n", rr, b); break; }
    uint64_t *p = iio_buffer_start(rb);
    size_t nb = (char *)iio_buffer_end(rb) - (char *)p;
    nb /= 8;
    for (size_t i = 0; i < nb; i++) {
      uint64_t v = p[i];
      beats++;
      if (cn == 0) {
        if (v == 0) { zero++; continue; }
        if ((uint32_t)(v >> 24 & 0xFF) != 0xC5) { bad++; continue; }
      }
      carry[cn++] = v;
      uint32_t lo = (uint32_t)carry[0], nbt = lo & 0xFF, type = lo >> 20 & 0xF;
      if (cn < nbt + 1) continue;
      uint8_t chk = 0;
      for (size_t j = 1; j <= nbt; j++)
        for (int k = 0; k < 8; k++) chk ^= (uint8_t)(carry[j] >> (8 * k));
      if (chk != ((lo >> 8) & 0xFF)) { bad++; cn = 0; continue; }
      if (type == 2) {
        nstat++;
        last_ts = (uint32_t)(carry[1] >> 32);
        last_sent = (uint32_t)carry[2];
        last_under = (uint32_t)(carry[2] >> 32);
        if (!have_under) { first_under = last_under; have_under = 1; }
      } else if (type == 1) {
        uint32_t hi = (uint32_t)(carry[0] >> 32);
        nsamp_rec++;
        if ((hi >> 16 & 1) && !((hi >> 16) & 8)) wins_seen++;
        for (size_t j = 2; j <= nbt; j++)
          for (int k = 0; k < 2; k++) {
            int16_t I = (int16_t)(carry[j] >> (32 * k)), Q = (int16_t)(carry[j] >> (32 * k + 16));
            pw += (double)I * I + (double)Q * Q;
            nsamp++;
          }
      }
      cn = 0;
    }
  }

  gpio(0, 0x800);
  iio_buffer_destroy(tb);
  iio_buffer_destroy(rb);
  iio_device_debug_attr_write(phy, "loopback", "0");
  park();

  double rms = nsamp ? sqrt(pw / nsamp / 2) : 0;
  printf("beats %llu (zero %llu, bad %llu)\n", (unsigned long long)beats, (unsigned long long)zero,
         (unsigned long long)bad);
  printf("STATUS records %llu, last ts %u, TS packets sent %u, underruns %u (first seen %u)\n",
         (unsigned long long)nstat, last_ts, last_sent, last_under, first_under);
  printf("SAMPLES records %llu, windows started %u of %zu, samples %llu, rms %.0f LSB (%.1f dBFS)\n",
         (unsigned long long)nsamp_rec, wins_seen, nwin, (unsigned long long)nsamp, rms,
         rms > 0 ? 20 * log10(rms / 32768) : -999.0);
  int ok = nstat >= 3 && last_under > first_under && wins_seen >= 1 && rms > 100;
  printf("%s\n", ok ? "PASS" : "FAIL");
  iio_context_destroy(ctx);
  return ok ? 0 : 1;
}
