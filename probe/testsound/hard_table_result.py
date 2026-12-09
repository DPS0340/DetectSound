# Reads one run of the hard table test: the log of the iPhone with the time
# of the Mac in front of each line, and the marks of hard_table.py.
# Prints the stereo time of each direction and its fit to the model
# offset + size * cos(angle - angle of the speaker).
# Use: python3 hard_table_result.py <log> <marks> [turn: cw|ccw] [meters from the speaker to the middle of the iPhone]
# With the distance, the model of the last lines is the real difference of
# the two paths from a near speaker, not the cosine of a far one.
# "cw": the user turned the iPhone clockwise, seen from above, so the
# speaker moved counterclockwise from the top end.
import math, re, statistics, sys

log, marks = sys.argv[1], sys.argv[2]
turn = sys.argv[3] if len(sys.argv) > 3 else "cw"
BASELINE, SPEED = 0.126, 343.0
SIZE = BASELINE / SPEED * 1e6  # microseconds of the baseline that the app had at the test (0.126 m)
distance = float(sys.argv[4]) if len(sys.argv) > 4 else None

def model(degrees):
    """The time of the model for a speaker at this angle from the top end, in microseconds."""
    c = math.cos(math.radians(degrees))
    if distance is None: return SIZE * c
    far = math.sqrt(distance ** 2 + (BASELINE / 2) ** 2 + distance * BASELINE * c)
    near = math.sqrt(distance ** 2 + (BASELINE / 2) ** 2 - distance * BASELINE * c)
    return (far - near) / SPEED * 1e6
stereo, blocks = [], []
for line in open(log, errors="replace"):
    m = re.match(r"(\d+\.\d+) (.*)", line)
    if not m: continue
    t, text = float(m.group(1)), m.group(2)
    s = re.search(r"\[stereo\] left first by\s*([+-]?\d+) us, left louder by\s*([+-]?[\d.]+) dB, score ([\d.]+), contrast ([\d.]+), loudness ([-\d.]+) dB, heading ([-\d.]+)", text)
    if s: stereo.append((t,) + tuple(float(v) for v in s.groups()))
    b = re.search(r"\[direction\] block: time ([+-]?\d+) us \(plain ([^)]*)\), level ([\d.]+) dB \(room ([\d.]+)\), top end at ([-\d.]+)", text)
    if b: blocks.append((t, float(b.group(1)), float(b.group(3)), float(b.group(5))))

def spread(values):
    return statistics.pstdev(values) if len(values) > 1 else 0.0

rows, headings = [], []
print("direction  values  median   mean  spread  loudness  left-right  contrast  heading | app values  app median  top end")
for line in open(marks):
    m = re.match(r"direction (\d+) start ([\d.]+) end ([\d.]+)", line)
    if not m: continue
    angle, start, end = float(m.group(1)), float(m.group(2)) + 1.5, float(m.group(3)) - 1.0
    part = [v for v in stereo if start <= v[0] <= end]
    app = [v for v in blocks if start <= v[0] <= end]
    if not part:
        print("%9.0f  no values" % angle)
        continue
    times = [v[1] for v in part]
    rows.append((angle, statistics.median(times)))
    headings.append(statistics.median(v[6] for v in part))
    print("%9.0f  %6d  %+6.0f  %+5.0f  %6.1f  %8.0f  %+10.1f  %8.1f  %7.0f | %10d  %10s  %7s" % (
        angle, len(part), statistics.median(times), statistics.mean(times), spread(times),
        statistics.mean(v[5] for v in part), statistics.mean(v[2] for v in part), statistics.median(v[4] for v in part),
        statistics.median(v[6] for v in part), len(app),
        "%+.0f" % statistics.median(v[1] for v in app) if app else "none",
        "%.0f" % statistics.median(v[3] for v in app) if app else "none"))

def solve(matrix, values):
    # Least squares by the normal equations and Gauss steps.
    n = len(matrix[0])
    a = [[sum(r[i] * r[j] for r in matrix) for j in range(n)] + [sum(r[i] * v for r, v in zip(matrix, values))] for i in range(n)]
    for i in range(n):
        p = max(range(i, n), key=lambda k: abs(a[k][i]))
        a[i], a[p] = a[p], a[i]
        for k in range(n):
            if k != i:
                f = a[k][i] / a[i][i]
                a[k] = [x - f * y for x, y in zip(a[k], a[i])]
    return [a[i][n] / a[i][i] for i in range(n)]

def fit(rows, name):
    if len(rows) < 4:
        print("%s: too few directions (%d)" % (name, len(rows)))
        return
    sign = -1.0 if turn == "cw" else 1.0
    angles = [math.radians(sign * r[0]) for r in rows]
    values = [r[1] for r in rows]
    offset, c, s = solve([[1.0, math.cos(a), math.sin(a)] for a in angles], values)
    size, speaker = math.hypot(c, s), math.degrees(math.atan2(s, c))
    rest = [v - (offset + c * math.cos(a) + s * math.sin(a)) for a, v in zip(angles, values)]
    rms = math.sqrt(sum(x * x for x in rest) / len(rest))
    print("%s: offset %+.0f us, size %.0f us (model %.0f), speaker at %+.1f degrees from the top end at direction 0, rms %.0f us" % (name, offset, size, SIZE, speaker, rms))
    print("   rest of each direction (us): " + ", ".join("%.0f:%+.0f" % (r[0], x) for r, x in zip(rows, rest)))
    return speaker

print()
speaker = fit(rows, "all directions")
# The same fit with the turn that the compass of the iPhone measured.
if headings:
    turn = "cw"
    measured = [((h - headings[0]) % 360, r[1]) for h, r in zip(headings, rows)]
    fit(measured, "all directions, angles from the compass heading")
# The model with its own size and the speaker at 0: only the offset is free.
if rows:
    sign = -1.0 if turn == "cw" else 1.0
    rest = [(r[0], r[1] - model(sign * r[0])) for r in rows]
    name = "%.0f * cos(direction)" % SIZE if distance is None else "the path difference from a speaker at %.2f m (baseline %.3f m)" % (distance, BASELINE)
    print("value minus %s, speaker taken at 0 degrees (us): " % name + ", ".join("%.0f:%+.0f" % x for x in rest))
    top = [x[1] for x in rest if math.cos(math.radians(x[0])) > 0.01]
    bottom = [x[1] for x in rest if math.cos(math.radians(x[0])) < -0.01]
    if top and bottom:
        print("mean of these on the half of the top end: %+.0f us, on the half of the bottom end: %+.0f us" % (statistics.mean(top), statistics.mean(bottom)))
