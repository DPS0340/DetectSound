import sys, math, statistics
sys.path.insert(0,'/private/tmp/claude-501/s/323571309179/scratchpad')
from clap import load, onsets
FS=16000.0
def xcorr(a, b, b0, lags):
    # a: window; b: signal; value at lag k = sum a[i]*b[b0+k+i], normalized
    na=math.sqrt(sum(v*v for v in a))+1e-12; out=[]
    for k in lags:
        seg=b[b0+k:b0+k+len(a)]
        if b0+k<0 or len(seg)<len(a): out.append(0.0); continue
        nb=math.sqrt(sum(v*v for v in seg))+1e-12
        out.append(sum(x*y for x,y in zip(a,seg))/(na*nb))
    return out
def peak(c, lags, up=16):
    # band-limited interpolation of the correlation, returns (lag, value)
    best=(-2,0)
    n=len(c)
    for j in range((n-1)*up+1):
        x=j/up; v=0
        for i in range(max(0,int(x)-8),min(n,int(x)+9)):
            d=x-i
            if abs(d)<1e-9: v+=c[i]
            else:
                w=0.5+0.5*math.cos(math.pi*d/9)
                v+=c[i]*math.sin(math.pi*d)/(math.pi*d)*w
        if v>best[0]: best=(v,x)
    return lags[0]+best[1], best[0]
def measure(e, L, start, length):
    """window of the left channel from L+start, `length` samples: stereo time (us), lag to the watch (samples from 480), scores, energy"""
    l=e['left']; r=e['right']; w=e['watch']
    a=l[L+start:L+start+length]
    if len(a)<length: return None
    lags=list(range(-9,10))
    # right channel later than left by k: sound was in the left first: stereo time +k
    k,v=peak(xcorr(a,r,L+start,lags),lags)
    # The two devices do not record the same wave shape, so the lag to the
    # watch comes from the rise of the loudness, not from the wave.
    def rise(x, lo, hi):
        env=[abs(v) for v in x[lo-3:hi+3]]
        sm=[sum(env[i:i+4])/4 for i in range(len(env)-3)]
        return [max(sm[i+1]-sm[i],0) for i in range(len(sm)-1)]
    lw=list(range(-70,71))
    ra=rise(l,L-40,L+56)
    rw=rise(w,3,len(w)-3)
    kw,vw=peak(xcorr(ra,rw,L-43-480,lw),lw)
    return k/FS*1e6, kw, v, vw, math.sqrt(sum(x*x for x in a)/length)
if __name__=='__main__':
    ev=load(); first,last=int(sys.argv[2]),int(sys.argv[3])
    print('direct sound, window from 1 ms before the start to 2 ms after it')
    rows=[]
    for k in sorted(ev):
        if not first<=k<=last: continue
        e=ev[k]
        tau=float(e['notes'].split()[0].split('=')[1])
        for L in onsets(e['left']):
            if L<600 or L>6400: continue
            m=measure(e,L,-16,48)
            if not m or L-480-120<0 or L-480+200>len(e['watch']) or m[2]<0.6 or m[3]<0.5: continue
            # the watch heard the start kw samples later than the whole piece says
            tau_on=tau+m[1]/FS
            rows.append((k,L,m[0],tau_on,m[2],m[3]))
    t0=statistics.median(r[3] for r in rows)
    for r in rows: print('sound %3d start %4d: stereo %+6.1f us (score %.2f), tau from the middle %+.3f ms (score %.2f)'%(r[0],r[1],r[2],r[4],(r[3]-t0)*1000,r[5]))
