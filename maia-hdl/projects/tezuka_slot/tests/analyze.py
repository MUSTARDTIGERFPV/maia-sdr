"""analyze.py FILE FS {cs16|cs8} [skip]: strongest tone (Hz, dBFS) and the next spur in an IQ capture."""
import sys, numpy as np
f, fs, fmt = sys.argv[1], float(sys.argv[2]), sys.argv[3]
skip = int(sys.argv[4]) if len(sys.argv) > 4 else 0
if fmt == "cs16":
    d = np.fromfile(f, dtype="<i2").astype(float); full = 2048.0
else:
    d = np.fromfile(f, dtype="i1").astype(float); full = 128.0
x = (d[0::2] + 1j * d[1::2])[skip:]
n = 1 << int(np.log2(min(len(x), 1 << 16)))
x = x[:n]
w = np.blackman(n)
X = np.fft.fftshift(np.fft.fft(x * w)) / (np.sum(w) * full)
p = 20 * np.log10(np.abs(X) + 1e-12)
fr = np.fft.fftshift(np.fft.fftfreq(n, 1 / fs))
k = int(np.argmax(p))
p2 = p.copy(); p2[max(0, k - 20):k + 21] = -300
k2 = int(np.argmax(p2))
rms = np.sqrt(np.mean(np.abs(x) ** 2)) / full
print(f"{f}: n={n} peak {fr[k]/1e3:+.2f} kHz {p[k]:.1f} dBFS, next {fr[k2]/1e3:+.2f} kHz {p2[k2]:.1f} dBFS, "
      f"rms {20*np.log10(rms+1e-12):.1f} dBFS, mean I/Q {np.mean(x.real):.1f}/{np.mean(x.imag):.1f}")
