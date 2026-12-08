import sys, math, statistics
sys.path.insert(0,'/private/tmp/claude-501/s/323571309179/scratchpad')
from clap import load, onsets
from clap2 import xcorr, peak, measure, FS
ev=load(); drift=-15.2e-6
def run(length, kind):
    out=[]
    for k in sorted(ev):
        e=ev[k]
        if 'left' not in e: continue
        tau=float(e['notes'].split()[0].split('=')[1])
        for L in onsets(e['left']):
            if L<600 or L+length>7300 or L-480-120<0 or L-480+length+80>len(e['watch']): continue
            m=measure(e,L,-16,48)
            if not m or m[2]<0.6: continue
            l=e['left']; w=e['watch']; lags=list(range(-70,71))
            if kind=='wave':
                a=l[L-16:L-16+length]; kw,vw=peak(xcorr(a,w,L-16-480,lags),lags)
            else:
                # loudness in steps of one sample, smoothed over 1 ms
                def loud(x,lo,hi): 
                    return [math.sqrt(sum(v*v for v in x[i-8:i+8])/16) for i in range(lo,hi)]
                a=loud(l,L-16,L-16+length); b=loud(w,8,len(w)-8)
                ma=sum(a)/len(a); a=[v-ma for v in a]
                kw,vw=peak(xcorr(a,b,L-16-480-8,lags),lags)
            t=e['watch_start']+(L-480)/FS
            out.append((t,tau+kw/FS,m[0],vw))
    out.sort(); kept=[]
    for o in out:
        if kept and o[0]-kept[-1][0]<0.1: continue
        kept.append(o)
    t0=kept[0][0]
    vals=[(o[1]-drift*(o[0]-t0), max(-1,min(1,(o[2]-54)/300)), o[3]) for o in kept]
    best=None
    base=statistics.median(v[0] for v in vals)
    for i in range(-300,301):
        off=base+i*1e-5
        errs=sorted(min(abs((v-off)-0.5*math.sqrt(1-c*c)/343), abs((v-off)+0.5*math.sqrt(1-c*c)/343)) for v,c,s in vals)
        m=errs[len(errs)//2]
        if best is None or m<best[0]: best=(m,errs[int(len(errs)*0.8)],off)
    print('%s, window %4.1f ms: %d claps, score median %.2f, distance from the expected value: median %.2f ms, 80%% under %.2f ms'%(kind,length/16,len(kept),statistics.median(v[2] for v in vals),best[0]*1000,best[1]*1000))
    return kept
for kind in ('wave','loud'):
    for length in (48,160,320,640):
        run(length,kind)
