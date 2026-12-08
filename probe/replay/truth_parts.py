# Lists the truth record by part: the stereo times, the two bearings of the
# iPhone alone, and what the app put on the radar.
# Use: truth_parts.py <record folder> <log name>
import sys, statistics as st, re
R=sys.argv[1]
sections=[l.split() for l in open(R+'/sections.txt') if not l.startswith('#')]
events=[]   # (watch time, values, radar line or None)
last=None
for l in open(R+'/'+sys.argv[2],errors='replace'):
    if 'ambient: watch=' in l:
        d=dict(p.split('=',1) for p in l.split('ambient: ')[1].split() if '=' in p)
        last=[float(d['watch']),d,None]; events.append(last)
    elif 'ambient: radar' in l and last is not None:
        last[2]=l.split('ambient: radar ')[1].strip()
def gap(a,b): return abs((a-b+540)%360-180)
for name,a,b,n in sections:
    if a=='none' or name.endswith('gap'): continue
    ev=[e for e in events if float(a)<=e[0]<=float(b)]
    if not ev: continue
    top=st.median(float(e[1]['top']) for e in ev)
    stereo=[float(e[1]['stereo']) for e in ev if e[1]['stereo']!='none']
    radar=[e[2] for e in ev if e[2]]
    right=left=both=0; origin={}
    for r in radar:
        m=re.match(r'([\d.]+)( or ([\d.]+))?',r)
        o=r.split('from ')[1].split(',')[0].split(' ')[0] if 'from ' in r else '?'
        if m.group(3): both+=1; continue
        origin[o]=origin.get(o,0)+1
        side=(float(m.group(1))-top+360)%360
        if side<180: right+=1
        else: left+=1
    print('%-14s sounds %2d, iPhone %4.0f dB, watch %2.0f dB, stereo n=%2d middle %s (%s to %s) | radar %2d: Mac side %d, user side %d, both %d %s' % (
        name,len(ev),st.median(float(e[1]['phone']) for e in ev),st.median(float(e[1]['level']) for e in ev),len(stereo),
        '%+.0f' % st.median(stereo) if stereo else '-', '%+.0f' % min(stereo) if stereo else '-', '%+.0f' % max(stereo) if stereo else '-',
        len(radar),right,left,both,origin))
