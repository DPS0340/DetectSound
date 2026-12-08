import sys
sys.path.insert(0,'/private/tmp/claude-501/s/323571309179/scratchpad')
from clap import load, onsets
from clap2 import measure, FS
ev=load(); out=[]
for k in sorted(ev):
    e=ev[k]
    if 'left' not in e: continue
    tau=float(e['notes'].split()[0].split('=')[1])
    for L in onsets(e['left']):
        if L<600 or L>6400 or L-480-120<0 or L-480+200>len(e['watch']): continue
        m=measure(e,L,-16,48)
        if not m or m[2]<0.6 or m[3]<0.5: continue
        t=e['watch_start']+(L-480)/FS
        out.append((t,tau+m[1]/FS,m[0]))
# one clap can be in two pieces: keep one for each time
out.sort(); kept=[]
for o in out:
    if kept and o[0]-kept[-1][0]<0.1: continue
    kept.append(o)
for t,tau,st in kept:
    print('[pair] ambient: watch=%.6f tau=%.6f stereo=%+.1f top=312.7 flat=1.00 uwb=0.510 phoneMoves=0 phoneMoving=0 watchMoves=1 watchMoving=0'%(t,tau,st))
