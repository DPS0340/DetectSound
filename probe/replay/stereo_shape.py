# Looks at the two channels of the iPhone for single sounds of a record.
# Use: python3 stereo_shape.py <record folder> <log name> <first second> <last second>
import sys, struct, cmath, math
D=sys.argv[1]; LOG=sys.argv[2]; first=float(sys.argv[3]); last=float(sys.argv[4])
FS=16000.0
def load():
    data=open(D+'/ambient.bin','rb').read(); pos=0; ev={}
    for l in open(D+'/ambient.csv').read().split('\n')[1:]:
        if not l: continue
        p=l.split(','); n=int(p[4]); peak=float(p[5])
        if pos+2*n>len(data): break
        x=[v*peak/32000 for v in struct.unpack('<%dh'%n, data[pos:pos+2*n])]; pos+=2*n
        e=ev.setdefault(int(p[0]),{}); e[p[1]]=x; e['tau']=p[6].split()[0].split('=')[1]
    return ev
def fft(x, inverse=False):
    n=len(x)
    if n==1: return x
    even=fft(x[0::2],inverse); odd=fft(x[1::2],inverse)
    sign=1 if inverse else -1
    out=[0]*n
    for k in range(n//2):
        t=cmath.exp(sign*2j*math.pi*k/n)*odd[k]
        out[k]=even[k]+t; out[k+n//2]=even[k]-t
    return out
def curves(l, r, up=8):
    """The match of the two channels for each time shift: plain, and with each frequency at the same weight."""
    n=8192
    a=l[:n]+[0]*(n-len(l[:n])); b=r[:n]+[0]*(n-len(r[:n]))
    A=fft([complex(v) for v in a]); B=fft([complex(v) for v in b])
    lo=int(300/FS*n); hi=int(6000/FS*n)
    out=[]
    for weighted in (False, True):
        m=n*up; X=[0j]*m
        for k in range(lo,hi):
            c=B[k]*A[k].conjugate()   # peak at +lag when the right channel is later: the sound was in the left first
            if weighted: c=c/(abs(c)+1e-12)
            X[k]=c; X[m-k]=c.conjugate()
        y=fft(X,True)
        res={}
        for j in range(-14*up,14*up+1): res[j]=y[j % m].real
        top=max(abs(v) for v in res.values())+1e-12
        out.append({j:v/top for j,v in res.items()})
    return out
def peaks(c, up=8):
    ks=sorted(c)
    ps=[(c[k],k) for k in ks[1:-1] if c[k]>c[k-1] and c[k]>=c[k+1] and c[k]>0.25]
    ps.sort(reverse=True)
    return ' '.join('%+.0f us (%.2f)'%(k/up/FS*1e6,v) for v,k in ps[:4])
ev=load(); bytau={e['tau']:k for k,e in ev.items() if 'left' in e}
t0=None
for line in open(D+'/'+LOG,errors='replace'):
    if '[pair] ambient: watch=' not in line: continue
    d=dict(x.split('=') for x in line.split('ambient: ')[1].split())
    t=float(d['watch'])
    if t0 is None: t0=t
    if not first<=t-t0<=last or d['tau'] not in bytau: continue
    e=ev[bytau[d['tau']]]
    plain,weighted=curves(e['left'],e['right'])
    print('%5.1f s level %s app stereo %7s | plain peaks: %-44s | weighted peaks: %s'%(t-t0,d['level'],d['stereo'],peaks(plain),peaks(weighted)))
