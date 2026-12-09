# Compares three models of the stereo time on the runs in which the iPhone
# turned in its place. The angle of each part is the turn that the compass
# of the iPhone measured from the first part.
#   A: offset + size * cos(angle - speaker), all three free
#   B: offset + 367 * cos(angle - speaker), the size of the present baseline
#   C: 367 * cos(angle - speaker) + one offset for the half of the top end
#      and one for the half of the bottom end
# Use: python3 hard_table_models.py <log> <marks> [<marks> ...]
import math, re, statistics, sys

SIZE = 0.126 / 343.0 * 1e6
log = sys.argv[1]
stereo = []
for line in open(log, errors="replace"):
    s = re.match(r"(\d+\.\d+) \[stereo\] left first by\s*([+-]?\d+) us.*heading ([-\d.]+)", line)
    if s: stereo.append((float(s.group(1)), float(s.group(2)), float(s.group(3))))

def rows(marks):
    out, first = [], None
    for line in open(marks):
        m = re.match(r"direction (\d+) start ([\d.]+) end ([\d.]+)", line)
        if not m: continue
        part = [v for v in stereo if float(m.group(2)) + 1.5 <= v[0] <= float(m.group(3)) - 1.0]
        if not part: continue
        heading = statistics.median(v[2] for v in part)
        if first is None: first = heading
        # A clockwise turn of the iPhone moves the speaker the other way from the top end.
        out.append((-((heading - first) % 360), statistics.median(v[1] for v in part)))
    return out

def best(data, predict, count):
    """The speaker angle with the lowest error, on a grid of 0.1 degrees."""
    result = None
    for step in range(-300, 301):
        speaker = step / 10
        values = predict(data, speaker)
        if values is None: continue
        rms = math.sqrt(sum((v - d[1]) ** 2 for v, d in zip(values[0], data)) / max(len(data) - count, 1))
        if result is None or rms < result[0]: result = (rms, speaker, values[1])
    return result

def mean(values): return sum(values) / len(values) if values else 0.0

def modelA(data, speaker):
    c = [math.cos(math.radians(d[0] - speaker)) for d in data]
    mc, mv = mean(c), mean([d[1] for d in data])
    size = sum((x - mc) * (d[1] - mv) for x, d in zip(c, data)) / sum((x - mc) ** 2 for x in c)
    offset = mv - size * mc
    return [offset + size * x for x in c], "offset %+.0f us, size %.0f us" % (offset, size)

def modelB(data, speaker):
    c = [math.cos(math.radians(d[0] - speaker)) for d in data]
    offset = mean([d[1] - SIZE * x for x, d in zip(c, data)])
    return [offset + SIZE * x for x in c], "offset %+.0f us" % offset

def modelC(data, speaker):
    c = [math.cos(math.radians(d[0] - speaker)) for d in data]
    top = mean([d[1] - SIZE * x for x, d in zip(c, data) if x > 0])
    bottom = mean([d[1] - SIZE * x for x, d in zip(c, data) if x <= 0])
    return [(top if x > 0 else bottom) + SIZE * x for x in c], "top half %+.0f us, bottom half %+.0f us" % (top, bottom)

def report(name, data):
    print("%s (%d values)" % (name, len(data)))
    for label, model, count in (("A, size free", modelA, 3), ("B, size 367", modelB, 2), ("C, size 367 and two offsets", modelC, 3)):
        rms, speaker, text = best(data, model, count)
        print("   %-28s %s, speaker at %+.1f degrees, rms %.0f us" % (label + ":", text, speaker, rms))

groups = {}
for marks in sys.argv[2:]:
    name = re.sub(r".*marks-(.*)\.txt", r"\1", marks)
    data = rows(marks)
    print("%s: " % name + ", ".join("%.0f:%+.0f" % (-d[0], d[1]) for d in data))
    report(name, data)
    groups.setdefault(re.sub(r"-\d+$", "", name), []).extend(data)
for name, data in groups.items(): report(name + ", both runs", data)
report("all runs", [d for data in groups.values() for d in data])
