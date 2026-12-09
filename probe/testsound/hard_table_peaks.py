# Prints the cross correlation of the two channels for each direction of a
# hard table run: the five highest peaks between -800 and +800 us, with
# their height as a share of the highest one. It shows whether a peak moves
# with the direction or stays at a fixed time.
# Use: python3 hard_table_peaks.py <stereo-test.bin> <log> <marks> [low Hz] [high Hz]
import cmath, math, re, struct, sys

RATE, BLOCK, N, UP = 16000, 8000, 8192, 8
low = float(sys.argv[4]) if len(sys.argv) > 4 else 300
high = float(sys.argv[5]) if len(sys.argv) > 5 else 7000

def fft(x, inverse=False):
    n = len(x)
    if n == 1: return x
    even, odd = fft(x[0::2], inverse), fft(x[1::2], inverse)
    sign = 1 if inverse else -1
    out = [0j] * n
    for k in range(n // 2):
        t = cmath.exp(sign * 2j * math.pi * k / n) * odd[k]
        out[k], out[k + n // 2] = even[k] + t, even[k] - t
    return out

blockTime = {}
for line in open(sys.argv[2], errors="replace"):
    m = re.match(r"(\d+\.\d+) \[stereo\].*block (\d+)", line)
    if m: blockTime[int(m.group(2))] = float(m.group(1))
data = open(sys.argv[1], "rb")
window = [0.5 - 0.5 * math.cos(2 * math.pi * i / BLOCK) for i in range(BLOCK)]
print("band %.0f to %.0f Hz. peaks as time in us (more than 0: left first) and height against the highest; a minus height is a peak below zero" % (low, high))
for line in open(sys.argv[3]):
    m = re.match(r"direction (\d+) start ([\d.]+) end ([\d.]+)", line)
    if not m: continue
    start, end = float(m.group(2)) + 2.0, float(m.group(3)) - 1.5
    numbers = [n for n, t in sorted(blockTime.items()) if start <= t - 0.5 and t <= end][:10]
    cross = [0j] * N
    for n in numbers:
        data.seek(n * 4 * BLOCK)
        v = struct.unpack("<%dh" % (2 * BLOCK), data.read(4 * BLOCK))
        L = fft([a * w for a, w in zip(v[0::2], window)] + [0.0] * (N - BLOCK))
        R = fft([a * w for a, w in zip(v[1::2], window)] + [0.0] * (N - BLOCK))
        for k in range(N // 2): cross[k] += R[k] * L[k].conjugate()
    spec = [0j] * (N * UP)
    for k in range(int(low * N / RATE), int(high * N / RATE)):
        c = cross[k] / abs(cross[k]) if abs(cross[k]) > 0 else 0j
        spec[k], spec[N * UP - k] = c, c.conjugate()
    corr = [v.real for v in fft(spec, inverse=True)]
    limit = int(800e-6 * RATE * UP)
    lags = list(range(-limit, limit + 1))
    value = lambda i: corr[i % (N * UP)]
    peaks = [i for i in lags[1:-1] if abs(value(i)) > abs(value(i - 1)) and abs(value(i)) >= abs(value(i + 1)) and value(i) * value(i - 1) > 0]
    peaks.sort(key=lambda i: -abs(value(i)))
    top = abs(value(peaks[0]))
    print("%4s: " % m.group(1) + "  ".join("%+5.0f (%+.2f)" % (i / (RATE * UP) * 1e6, value(i) / top) for i in peaks[:5]))
