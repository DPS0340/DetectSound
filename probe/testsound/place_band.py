# Measures the time between the two iPhone channels again, in chosen bands,
# on the saved sound of a place record, and writes copies of the log with
# the new time in the field "stereo=". The place tools then run on the copies.
# The measure: cross spectrum of frames of 1024 samples, each frequency
# divided by the sum of its sizes over the frames, the bins of the band
# only, the highest place of the match inside -520 to +520 us.
# Use: python3 place_band.py <record folder> <log> <out prefix> <low>-<high>:<size us> [...]
# For each band it writes <out prefix>-<low>-<high>.log (the time as
# measured) and <out prefix>-<low>-<high>-as435.log (the time times
# 435 / size, for a tool that has the size 435 us built in).
import cmath, math, re, struct, sys

folder, log, prefix = sys.argv[1], sys.argv[2], sys.argv[3]
bands = []
for text in sys.argv[4:]:
    m = re.match(r"(\d+)-(\d+):([\d.]+)", text)
    bands.append((float(m.group(1)), float(m.group(2)), float(m.group(3))))
RATE, N, STEPS, INNER, WIDE = 16000.0, 1024, 8, 520.0, 1000.0

def fft(x):
    n = len(x)
    if n == 1: return x
    even, odd = fft(x[0::2]), fft(x[1::2])
    out = [0j] * n
    for k in range(n // 2):
        t = cmath.exp(-2j * math.pi * k / n) * odd[k]
        out[k], out[k + n // 2] = even[k] + t, even[k] - t
    return out

WINDOW = [0.5 - 0.5 * math.cos(2 * math.pi * i / N) for i in range(N)]
def cross(left, right):
    total, size, start = [0j] * (N // 2), [0.0] * (N // 2), 0
    while start + N <= min(len(left), len(right)):
        a = fft([complex(left[start + i] * WINDOW[i]) for i in range(N)])
        b = fft([complex(right[start + i] * WINDOW[i]) for i in range(N)])
        for k in range(1, N // 2):
            v = b[k] * a[k].conjugate()
            total[k] += v
            size[k] += abs(v)
        start += N // 2
    return [total[k] / size[k] if size[k] > 0 else 0j for k in range(N // 2)]

def measure(c, low, high):
    """The highest place inside the inner range and over the whole range, in us."""
    bins = range(int(math.ceil(low / RATE * N)), int(high / RATE * N) + 1)
    reach = int(WIDE * 1e-6 * RATE * STEPS)
    curve = []
    for lag in range(-reach, reach + 1):
        turn = 2 * math.pi * lag / STEPS / N
        curve.append(sum((c[k] * cmath.exp(1j * turn * k)).real for k in bins))
    def top(lo, hi):
        i = max(range(lo, hi + 1), key=lambda j: curve[j])
        shift = 0.0
        if 0 < i < len(curve) - 1 and curve[i] >= curve[i - 1] and curve[i] >= curve[i + 1]:
            a, b, d = curve[i - 1], curve[i], curve[i + 1]
            if a - 2 * b + d != 0: shift = (a - d) / (2 * (a - 2 * b + d))
        return (i - reach + shift) / STEPS / RATE * 1e6
    inner = int(INNER * 1e-6 * RATE * STEPS)
    return top(reach - inner, reach + inner), top(0, 2 * reach)

# The saved sound, by the start of the piece on the watch clock.
data, pos, pieces, current = open(folder + "/ambient.bin", "rb").read(), 0, {}, {}
for line in open(folder + "/ambient.csv").read().split("\n")[1:]:
    if not line: continue
    p = line.split(",")
    n, peak = int(p[4]), float(p[5])
    if pos + 2 * n > len(data): break
    samples = [v * peak / 32000 for v in struct.unpack("<%dh" % n, data[pos:pos + 2 * n])]
    pos += 2 * n
    e = pieces.setdefault(int(p[0]), {})
    e[p[1]] = samples
    if p[1] == "watch": e["name"] = p[2]
by_name = {e["name"]: e for e in pieces.values() if "left" in e and "right" in e and "name" in e}

LEAD = int(0.03 * RATE)   # the saved channels have 0.03 s before and after the piece of the app
lines, rows = open(log, errors="replace").read().split("\n"), []
outs = {b: [[], []] for b in bands}
for line in lines:
    m = re.search(r"ambient: watch=(\S+) .*?stereo=(\S+)", line)
    if not m or m.group(2) == "none" or m.group(1) not in by_name:
        for b in bands:
            outs[b][0].append(line); outs[b][1].append(line)
        continue
    e = by_name[m.group(1)]
    c = cross(e["left"][LEAD:-LEAD], e["right"][LEAD:-LEAD])
    row = [float(m.group(2))]
    for b in bands:
        inner, wide = measure(c, b[0], b[1])
        row += [inner, wide]
        outs[b][0].append(re.sub(r"stereo=\S+", "stereo=%.1f" % inner, line, count=1))
        outs[b][1].append(re.sub(r"stereo=\S+", "stereo=%.1f" % (inner * 435.0 / b[2]), line, count=1))
    rows.append(row)
for b in bands:
    name = "%s-%.0f-%.0f" % (prefix, b[0], b[1])
    open(name + ".log", "w").write("\n".join(outs[b][0]))
    open(name + "-as435.log", "w").write("\n".join(outs[b][1]))

def middle(v):
    v = sorted(v)
    return v[len(v) // 2] if v else float("nan")
print("%s: %d sounds with a stereo time and saved sound" % (log, len(rows)))
for i, b in enumerate(bands):
    inner = [r[1 + 2 * i] for r in rows]; wide = [r[2 + 2 * i] for r in rows]; app = [r[0] for r in rows]
    print("band %.0f to %.0f Hz: within 60 us of the value of the app %d of %d, middle size of the difference %.0f us; the search over -1000 to +1000 us gives another value (more than 60 us away) in %d sounds, outside the inner range in %d" % (
        b[0], b[1], sum(1 for a, v in zip(app, inner) if abs(a - v) <= 60), len(rows), middle([abs(a - v) for a, v in zip(app, inner)]),
        sum(1 for v, w in zip(inner, wide) if abs(v - w) > 60), sum(1 for w in wide if abs(w) > INNER)))
print("app | " + " | ".join("%.0f-%.0f" % (b[0], b[1]) for b in bands))
for r in rows:
    print("%+5.0f | " % r[0] + " | ".join("%+5.0f" % r[1 + 2 * i] for i in range(len(bands))))
