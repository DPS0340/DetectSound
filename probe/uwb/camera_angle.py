# Compares the horizontal angle that UWB with camera assistance gives with
# the angle from the camera tracking of the iPhone.
# The record has lines "uwb pose:" with the UWB distance, the UWB angle,
# the place of the iPhone, the line that the back camera looks along, and
# the place of the other device as the session estimates it.
# The reference: the other device does not move, so one place must explain
# all distances. The tool finds that place from the distances alone, then
# computes for each line the angle from the camera line to that place.
# Use: python3 camera_angle.py <log> <first time> <last time>
import math, re, sys

log, first, last = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
rows, converged, state = [], [], "not converged"
for line in open(log, errors="replace"):
    t = re.match(r"(\d+\.\d+) ", line)
    if not t: continue
    time = float(t.group(1))
    if "uwb camera: converged" in line: state = "converged"
    elif "uwb camera: not converged" in line: state = "not converged"
    m = re.search(r"uwb pose: distance ([\d.-]+), angle (\S+), place (\S+) (\S+) (\S+), looks (\S+) (\S+) (\S+), other (none|\S+ \S+ \S+), tracking (\w+)", line)
    if not m or not first <= time <= last: continue
    rows.append(dict(t=time - first, d=float(m.group(1)), a=None if m.group(2) == "none" else float(m.group(2)),
                     p=[float(m.group(i)) for i in (3, 4, 5)], f=[float(m.group(i)) for i in (6, 7, 8)],
                     o=None if m.group(9) == "none" else [float(v) for v in m.group(9).split()],
                     track=m.group(10), state=state))

def middle(values):
    v = sorted(values)
    return v[len(v) // 2] if v else float("nan")
def spread(a, b): return (a - b + 180) % 360 - 180

def fit(data, with_bias):
    """The place that explains the distances best (least squares, robust in the second pass)."""
    w = [sum(r["p"][i] for r in data) / len(data) for i in range(3)]
    w[2] += 0.2
    bias, keep = 0.0, data
    for step in range(60):
        n = 4 if with_bias else 3
        A = [[0.0] * n for _ in range(n)]; g = [0.0] * n
        for r in keep:
            v = [w[i] - r["p"][i] for i in range(3)]
            length = math.sqrt(sum(x * x for x in v)) or 1e-9
            row = [x / length for x in v] + ([-1.0] if with_bias else [])
            res = r["d"] - (length - bias)
            for i in range(n):
                g[i] += row[i] * res
                for j in range(n): A[i][j] += row[i] * row[j]
        for i in range(n): A[i][i] += 1e-9
        # Gauss elimination.
        for i in range(n):
            piv = max(range(i, n), key=lambda k: abs(A[k][i]))
            A[i], A[piv] = A[piv], A[i]; g[i], g[piv] = g[piv], g[i]
            for k in range(i + 1, n):
                q = A[k][i] / A[i][i]
                for j in range(i, n): A[k][j] -= q * A[i][j]
                g[k] -= q * g[i]
        x = [0.0] * n
        for i in reversed(range(n)):
            x[i] = (g[i] - sum(A[i][j] * x[j] for j in range(i + 1, n))) / A[i][i]
        for i in range(3): w[i] += x[i]
        if with_bias: bias += x[3]
        if step == 30:
            res = [abs(r["d"] - (math.dist(w, r["p"]) - bias)) for r in data]
            limit = 3 * middle(res) + 0.01
            keep = [r for r, e in zip(data, res) if e <= limit]
    res = [r["d"] - (math.dist(w, r["p"]) - bias) for r in keep]
    return w, bias, math.sqrt(sum(e * e for e in res) / len(res)), len(keep)

def expected(r, w):
    """Degrees from the line of the back camera to the place, in the level plane, more than 0 to the right."""
    fx, fz = r["f"][0], r["f"][2]
    vx, vz = w[0] - r["p"][0], w[2] - r["p"][2]
    return math.degrees(math.atan2(-vx * fz + vz * fx, vx * fx + vz * fz))

good = [r for r in rows if r["track"] == "normal"]
print("lines %d, with normal camera tracking %d, with a UWB angle %d, with the place from the session %d" % (
    len(rows), len(good), sum(1 for r in rows if r["a"] is not None), sum(1 for r in rows if r["o"])))
xs = [[r["p"][i] for r in good] for i in range(3)]
print("the iPhone moved over %.2f m (x), %.2f m (up), %.2f m (z); UWB distance %.2f to %.2f m" % (
    max(xs[0]) - min(xs[0]), max(xs[1]) - min(xs[1]), max(xs[2]) - min(xs[2]), min(r["d"] for r in good), max(r["d"] for r in good)))
for with_bias in (False, True):
    w, bias, rms, kept = fit(good, with_bias)
    print("place from the distances%s: %.3f %.3f %.3f, %s, rms of the distances %.1f cm (%d of %d lines kept)" % (
        " and one constant" if with_bias else "", w[0], w[1], w[2],
        "constant %+.1f cm" % (bias * 100) if with_bias else "no constant", rms * 100, kept, len(good)))
    if not with_bias: place = w
others = [r["o"] for r in rows if r["o"]]
if others:
    mid = [middle([o[i] for o in others]) for i in range(3)]
    print("place from the session (middle of %d): %.3f %.3f %.3f, %.1f cm from the place from the distances; it moved over %.1f, %.1f, %.1f cm" % (
        len(others), mid[0], mid[1], mid[2], math.dist(mid, place) * 100,
        *[(max(o[i] for o in others) - min(o[i] for o in others)) * 100 for i in range(3)]))

def report(name, data):
    errors = [spread(r["a"], expected(r, place)) for r in data]
    if not errors:
        print("%-46s no lines" % name); return
    size = sorted(abs(e) for e in errors)
    print("%-46s %3d lines, middle error %+5.1f, middle size %5.1f, 90 percent under %5.1f, over 30 degrees: %d" % (
        name, len(errors), middle(errors), middle(size), size[int(len(size) * 0.9)] if len(size) > 1 else size[0], sum(1 for e in size if e > 30)))

angled = [r for r in good if r["a"] is not None]
print("\nerror of the UWB angle against the angle from the tracking and the place from the distances (degrees)")
report("all lines with an angle", angled)
level = [r for r in angled if abs(r["f"][1]) <= 0.5]
report("camera line within 30 degrees of level", level)
report("camera line more than 30 degrees from level", [r for r in angled if abs(r["f"][1]) > 0.5])
report("state converged", [r for r in level if r["state"] == "converged"])
report("state not converged", [r for r in level if r["state"] != "converged"])
for low, high in ((0, 30), (30, 60), (60, 100), (100, 181)):
    report("true angle %d to %d from the camera line" % (low, high), [r for r in level if low <= abs(expected(r, place)) < high])
for low, high in ((0, 0.2), (0.2, 0.35), (0.35, 9)):
    report("distance %.2f to %.2f m" % (low, high), [r for r in level if low <= r["d"] < high])
# The same with the place that the session itself gives at each line. This
# shows whether the angle and the place of the session agree; it is not a
# test against an outside reference.
own = [r for r in angled if r["o"]]
def own_error(r): return spread(r["a"], expected(r, r["o"]))
def flat(r, w): return math.hypot(w[0] - r["p"][0], w[2] - r["p"][2])
for name, data in (("all", own), ("camera near level", [r for r in own if abs(r["f"][1]) <= 0.5])):
    size = sorted(abs(own_error(r)) for r in data)
    if size: print("UWB angle against the place of the session, %s: %d lines, middle size %.1f, 90 percent under %.1f" % (name, len(size), size[len(size) // 2], size[int(len(size) * 0.9)]))
print("\nby the level distance from the iPhone to the place (a place error of 5 cm turns the reference by atan(5 cm / distance))")
for low, high in ((0, 0.15), (0.15, 0.3), (0.3, 0.5), (0.5, 9)):
    part = [r for r in angled if low <= flat(r, place) < high]
    report("level distance %.2f to %.2f m" % (low, high), part)
    report("   of these, camera near level", [r for r in part if abs(r["f"][1]) <= 0.5])
missing = [r for r in good if r["a"] is None and abs(r["f"][1]) <= 0.5 and r["t"] > 0]
print("\nlines without a UWB angle (camera near level): %d; their true angle from the camera line, middle size %.0f degrees" % (
    len(missing), middle([abs(expected(r, place)) for r in missing])))
print("\ntime s, state, distance m, UWB angle, angle from the tracking, error (each fourth line with an angle)")
for r in angled[::4]:
    e = expected(r, place)
    print("%6.1f %-13s %.2f %+7.1f %+7.1f %+6.1f  level distance %.2f m, camera %+3.0f degrees from level" % (r["t"], r["state"], r["d"], r["a"], e, spread(r["a"], e), flat(r, place), math.degrees(math.asin(max(-1, min(1, r["f"][1]))))))
