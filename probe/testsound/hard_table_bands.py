# Looks at the raw two channel sound of a hard table run in bands.
# For each direction it gives, per band, the time between the channels
# (plain cross correlation of the band and the same with each frequency at
# the same weight) and the level of each channel.
# Use: python3 hard_table_bands.py <stereo-test.bin> <log> <marks>
import cmath, math, re, struct, sys

RATE, BLOCK, N, UP = 16000, 8000, 8192, 8
BANDS = [(300, 1000), (1000, 2000), (2000, 4000), (4000, 7000), (300, 7000)]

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
size = data.seek(0, 2)

def block(number):
    if (number + 1) * 4 * BLOCK > size: return None
    data.seek(number * 4 * BLOCK)
    v = struct.unpack("<%dh" % (2 * BLOCK), data.read(4 * BLOCK))
    return [x / 32767 for x in v[0::2]], [x / 32767 for x in v[1::2]]

def delay(cross, low, high, whiten):
    spec = [0j] * (N * UP)
    for k in range(int(low * N / RATE), int(high * N / RATE)):
        c = cross[k]
        if whiten and abs(c) > 0: c /= abs(c)
        spec[k] = c
        spec[N * UP - k] = c.conjugate()
    corr = [v.real for v in fft(spec, inverse=True)]
    limit = 12 * UP
    best = max(range(-limit, limit + 1), key=lambda i: corr[i % (N * UP)])
    return best / (RATE * UP) * 1e6

print("the time is plain / with equal weight of each frequency, in us (more than 0: the left channel first); levels in dB of the left, and left minus right")
print("direction  blocks  " + "  ".join("%5d-%-5d Hz        " % b for b in BANDS))
for line in open(sys.argv[3]):
    m = re.match(r"direction (\d+) start ([\d.]+) end ([\d.]+)", line)
    if not m: continue
    start, end = float(m.group(2)) + 2.0, float(m.group(3)) - 1.5
    numbers = [n for n, t in sorted(blockTime.items()) if start <= t - 0.5 and t <= end][:12]
    cross, pl, pr, used = [0j] * N, [0.0] * N, [0.0] * N, 0
    for n in numbers:
        pair = block(n)
        if pair is None: continue
        window = [0.5 - 0.5 * math.cos(2 * math.pi * i / BLOCK) for i in range(BLOCK)]
        L = fft([a * w for a, w in zip(pair[0], window)] + [0.0] * (N - BLOCK))
        R = fft([a * w for a, w in zip(pair[1], window)] + [0.0] * (N - BLOCK))
        for k in range(N // 2):
            # The peak is at the time by which the right channel is late.
            cross[k] += R[k] * L[k].conjugate()
            pl[k] += abs(L[k]) ** 2
            pr[k] += abs(R[k]) ** 2
        used += 1
    if used == 0:
        print("%9s  no sound in the file" % m.group(1))
        continue
    cells = []
    for low, high in BANDS:
        a, b = int(low * N / RATE), int(high * N / RATE)
        left = 10 * math.log10(sum(pl[a:b]) / used / N / BLOCK + 1e-20)
        right = 10 * math.log10(sum(pr[a:b]) / used / N / BLOCK + 1e-20)
        cells.append("%+5.0f/%+5.0f %4.0f %+5.1f" % (delay(cross, low, high, False), delay(cross, low, high, True), left, left - right))
    print("%9s  %6d  %s" % (m.group(1), used, "  ".join(cells)))
