# The level of each sound at the watch minus the level at the iPhone, from
# the saved pieces of a record, by part of the record. It shows if the level
# difference can tell a near source from a far one.
# Use: python3 probe/range/levels.py <record folder>
import sys, array, math, statistics as st
R = sys.argv[1]
sections = [l.split() for l in open(R + '/sections.txt') if not l.startswith('#')]
data = open(R + '/ambient.bin', 'rb').read()
position = 0
events = {}
for line in open(R + '/ambient.csv').read().split('\n')[1:]:
    p = line.split(',')
    if len(p) < 6: break
    count, peak = int(p[4]), float(p[5])
    if position + 2 * count > len(data): break
    if p[1] in ('watch', 'left', 'right'):
        a = array.array('h'); a.frombytes(data[position:position + 2 * count])
        if p[1] != 'watch': a = a[480:len(a) - 480]      # 0.03 s of lead on each side
        scale = peak / 32000
        power = sum(x * x for x in a) / max(len(a), 1) * scale * scale
        events.setdefault(p[0], {})[p[1]] = 10 * math.log10(max(power, 1e-20))
        if p[1] == 'watch': events[p[0]]['time'] = float(p[2])
    position += 2 * count
print('part: sounds, level at the watch, at the left channel, at the right channel, watch minus left (middle, lowest to highest), left minus right')
for name, a, b, n in sections:
    if a == 'none' or name.endswith('gap') or name.startswith('move') or name == 'end': continue
    ev = [e for e in events.values() if 'time' in e and 'left' in e and 'right' in e and float(a) <= e['time'] <= float(b)]
    if not ev: continue
    d = sorted(e['watch'] - e['left'] for e in ev)
    print('%-14s %2d  watch %6.1f  left %6.1f  right %6.1f  watch-left %+6.1f (%+.1f to %+.1f)  left-right %+5.1f' % (
        name, len(ev), st.median(e['watch'] for e in ev), st.median(e['left'] for e in ev), st.median(e['right'] for e in ev),
        st.median(d), d[0], d[-1], st.median(e['left'] - e['right'] for e in ev)))
