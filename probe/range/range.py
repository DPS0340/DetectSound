# Can the iPhone and the watch give the distance of a source, not only its
# direction? This simulation gives the answer in numbers.
#
# Flat model. The two channels of the iPhone are 12.6 cm apart on its long
# axis. The watch is at one or three places near the iPhone. For each sound
# the app has the time between the two channels and the time between the
# watch and the iPhone. The estimate of the source is the place on a grid
# that fits these times best. The errors are: the two times, and the place
# of the watch, which the estimate does not know exactly.
# Use: python3 probe/range/range.py
import math, random
C = 343.0
ML, MR = (0.063, 0.0), (-0.063, 0.0)
PLACES = [(0.0, -0.30), (-0.20, -0.30), (0.25, -0.20)]

def dist(a, b): return math.hypot(a[0] - b[0], a[1] - b[1])

def times(source, places):
    out = [(dist(source, MR) - dist(source, ML)) / C]
    out += [(dist(source, p) - dist(source, ML)) / C for p in places]
    return out

RANGES = [0.25 * (40 / 0.25) ** (i / 59) for i in range(60)]
ANGLES = [math.radians(a) for a in range(0, 360, 3)]
GRID = [(r, a, (r * math.cos(a), r * math.sin(a))) for r in RANGES for a in ANGLES]

def estimate(measured, places, weights):
    best, found = 1e99, None
    for r, a, s in GRID:
        model = times(s, places)
        cost = sum(((m - t) / w) ** 2 for m, t, w in zip(measured, model, weights))
        if cost < best: best, found = cost, (r, a)
    return found

def run(name, count, stereo_error, tau_error, place_error, trials=120):
    random.seed(3)
    print(name)
    for r in (0.5, 1.0, 2.0, 4.0):
        got, side, near = [], 0, 0
        for _ in range(trials):
            angle = math.radians(random.uniform(30, 150))
            source = (r * math.cos(angle), r * math.sin(angle))
            true_places = [(p[0] + random.gauss(0, place_error), p[1] + random.gauss(0, place_error)) for p in PLACES[:count]]
            measured = times(source, true_places)
            measured[0] += random.gauss(0, stereo_error)
            for k in range(1, len(measured)): measured[k] += random.gauss(0, tau_error)
            weights = [stereo_error] + [math.hypot(tau_error, place_error / C)] * count
            found = estimate(measured, PLACES[:count], weights)
            got.append(found[0])
            if math.sin(found[1]) > 0: side += 1
            if abs(math.degrees(found[1] - angle) % 360) < 15 or abs(math.degrees(found[1] - angle) % 360) > 345: near += 1
        got.sort()
        print('  source at %.1f m: distance estimate middle %.1f m, 8 of 10 between %.1f and %.1f m; right side %d%%; direction within 15 degrees %d%%' % (
            r, got[len(got) // 2], got[len(got) // 10], got[len(got) * 9 // 10], 100 * side // trials, 100 * near // trials))

run('today: one place of the watch, known to 5 cm, stereo 30 us, watch time 50 us', 1, 30e-6, 50e-6, 0.05)
run('today, three places of the watch', 3, 30e-6, 50e-6, 0.05)
run('better: three places known to 1 cm, stereo 10 us, watch time 20 us', 3, 10e-6, 20e-6, 0.01)
