# Tests which line the horizontal angle of UWB with camera assistance is
# measured from. The record must have the lines "uwb pose:" with the camera
# axes. For each line it computes the angle to the place of the other
# device (the place that the session itself gives) by several definitions
# and compares each with the angle that the session gives.
# Use: python3 angle_line.py <log> <first time> <last time>
import math, re, sys

log, first, last = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
N = r"([-\d.]+)"
rows = []
for line in open(log, errors="replace"):
    m = re.search(r"^(\d+\.\d+) .*uwb pose: distance " + N + r", angle (\S+), place " + N + " " + N + " " + N + ", looks " + N + " " + N + " " + N +
                  r", other (none|\S+ \S+ \S+), tracking (\w+).*axis x " + N + " " + N + " " + N + ", axis y " + N + " " + N + " " + N, line)
    if not m or not first <= float(m.group(1)) <= last: continue
    g = m.groups()
    angle = g[2].rstrip(",")
    if angle == "none" or g[9] == "none" or g[10] != "normal": continue
    f = lambda i: [float(g[i]), float(g[i + 1]), float(g[i + 2])]
    rows.append(dict(t=float(g[0]) - first, d=float(g[1]), a=float(angle), p=f(3), look=f(6), o=[float(v) for v in g[9].split()], x=f(11), y=f(14)))

dot = lambda a, b: sum(u * v for u, v in zip(a, b))
def level(reference, v):
    """Degrees in the level plane from the reference line to v, more than 0 to the right (seen from above)."""
    return math.degrees(math.atan2(-v[0] * reference[2] + v[2] * reference[0], v[0] * reference[0] + v[2] * reference[2]))
def spread(a, b): return (a - b + 180) % 360 - 180

def candidates(r):
    v = [r["o"][i] - r["p"][i] for i in range(3)]
    top = [-c for c in r["x"]]            # the top end of the iPhone (the camera x axis points to the bottom end)
    right = r["y"]                        # the right side of the iPhone, seen from the screen
    out = {}
    out["level plane, from the back camera line"] = level(r["look"], v)
    out["level plane, from the top end of the iPhone"] = level(top, v)
    out["level plane, from the camera line plus the top end"] = level([a + b for a, b in zip(r["look"], top)], v)
    out["plane of the iPhone axes: right side against camera line"] = math.degrees(math.atan2(dot(v, right), dot(v, r["look"])))
    out["plane of the screen: right side against top end"] = math.degrees(math.atan2(dot(v, right), dot(v, top)))
    return out

names = list(candidates(rows[0]))
print("lines with an angle, a place from the session and normal tracking: %d" % len(rows))
print("difference between the angle of the session and each definition (degrees)")
for name in names:
    for label, part in (("all", rows), ("level distance 0.2 m or more", [r for r in rows if math.hypot(r["o"][0] - r["p"][0], r["o"][2] - r["p"][2]) >= 0.2])):
        e = [spread(r["a"], candidates(r)[name]) for r in part]
        size = sorted(abs(x) for x in e)
        print("  %-58s %-30s %3d lines, middle %+6.1f, middle size %5.1f, 90 percent under %5.1f" % (name, label, len(e), sorted(e)[len(e) // 2], size[len(size) // 2], size[int(len(size) * 0.9)]))
best = min(names, key=lambda n: sorted(abs(spread(r["a"], candidates(r)[n])) for r in rows)[len(rows) // 2])
print("\nbest definition: " + best)
print("time s, distance, session angle, best definition, difference, camera pitch, top end from vertical, right side from level")
for r in rows[::6]:
    c = candidates(r)[best]
    print("%6.1f %.2f %+7.1f %+7.1f %+6.1f   %+4.0f %3.0f %+4.0f" % (r["t"], r["d"], r["a"], c, spread(r["a"], c), math.degrees(math.asin(r["look"][1])),
          math.degrees(math.acos(max(-1, min(1, -r["x"][1])))), math.degrees(math.asin(max(-1, min(1, r["y"][1]))))))
