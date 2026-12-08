# Compares measures of the time between the two iPhone channels on saved sound.
# For each sound: the value of the app, then for some bands the peak of the
# weighted match and the peak of its envelope (the envelope does not change
# when one channel has a constant phase shift).
# Use: python3 stereo_band.py <record folder> <log name> <first second> <last second>
import sys, struct, cmath, math
D=sys.argv[1]; LOG=sys.argv[2]; first=float(sys.argv[3]); last=float(sys.argv[4])
FS=16000.0; N=1024; UP=8
BANDS=[(300,7000),(2000,4000),(1500,5000),(1000,3000)]
def load():
    data=open(D+'/ambient.bin','rb').read(); pos=0; ev={}
    for l in open(D+'/ambient.csv').read().split('\n')[1:]:
        if not l: continue
        p=l.split(','); n=int(p[4]); peak=float(p[5])
        if pos+2*n>len(data): break
        x=[v*peak/32000 for v in struct.unpack('<%dh'%n, data[pos:pos+2*n])]; pos+=2*n
        e=ev.setdefault(int(p[0]),{}); e[p[1]]=x; e['tau']=p[6].split()[0].split('=')[1]
        if p[1]=='watch': e['watch']=p[2]   # the start on the watch clock names the sound; the tau can repeat
    return ev
def fft(x, sign=-1):
    n=len(x)
    if n==1: return x
    even=fft(x[0::2],sign); odd=fft(x[1::2],sign); out=[0]*n
    for k in range(n//2):
        t=cmath.exp(sign*2j*math.pi*k/n)*odd[k]
        out[k]=even[k]+t; out[k+n//2]=even[k]-t
    return out
WIN=[0.5-0.5*math.cos(2*math.pi*i/N) for i in range(N)]
def cross(l, r):
    """Cross spectrum summed over frames, each bin divided by the sum of its sizes."""
    c=[0j]*(N//2); size=[0.0]*(N//2); start=0
    while start+N<=min(len(l),len(r)):
        A=fft([complex(l[start+i]*WIN[i]) for i in range(N)]); B=fft([complex(r[start+i]*WIN[i]) for i in range(N)])
        for k in range(1,N//2):
            v=B[k]*A[k].conjugate(); c[k]+=v; size[k]+=abs(v)
        start+=N//2
    return [c[k]/size[k] if size[k]>0 else 0j for k in range(N//2)]
def measure(c, lo, hi):
    m=N*UP; X=[0j]*m
    for k in range(int(math.ceil(lo/FS*N)), int(hi/FS*N)+1): X[k]=c[k]
    y=fft(X,+1)   # one side only: the real part is the match, the size is its envelope
    reach=int(900e-6*FS*UP)
    js=range(-reach,reach+1)
    def top(f):
        j=max(js,key=lambda j:f(y[j%m])); a,b,cc=f(y[(j-1)%m]),f(y[j%m]),f(y[(j+1)%m])
        d=(a-cc)/(2*(a-2*b+cc)) if a-2*b+cc!=0 and abs(j)<reach else 0
        return (j+d)/UP/FS*1e6
    return top(lambda v:v.real), top(abs)
ev=load(); bytau={e['watch']:k for k,e in ev.items() if 'left' in e and 'right' in e and 'watch' in e}
print('  time  lvl score    app |'+''.join('  %5d-%-5d peak / envelope |'%b for b in BANDS)); t0=None
for line in open(D+'/'+LOG,errors='replace'):
    if '[pair] ambient: watch=' not in line: continue
    d=dict(x.split('=') for x in line.split('ambient: ')[1].split())
    t=float(d['watch'])
    if t0 is None: t0=t
    if not first<=t-t0<=last or d['watch'] not in bytau: continue
    e=ev[bytau[d['watch']]]; c=cross(e['left'],e['right'])
    print('%6.1f %4s %5s %6s |'%(t-t0,d['level'],d['score'],d['stereo'].split('.')[0])+''.join('  %+12.0f / %+8.0f   |'%measure(c,lo,hi) for lo,hi in BANDS))
