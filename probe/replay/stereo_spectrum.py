# Shows which frequencies hold the sound of the iPhone channels in a part of a record,
# and the time between the two channels that each frequency band gives.
# Use: python3 stereo_spectrum.py <record folder> <log name> <first second> <last second>
import sys, struct, cmath, math
D=sys.argv[1]; LOG=sys.argv[2]; first=float(sys.argv[3]); last=float(sys.argv[4])
FS=16000.0; N=4096; BAND=250.0
def load():
    data=open(D+'/ambient.bin','rb').read(); pos=0; ev={}
    for l in open(D+'/ambient.csv').read().split('\n')[1:]:
        if not l: continue
        p=l.split(','); n=int(p[4]); peak=float(p[5])
        if pos+2*n>len(data): break
        x=[v*peak/32000 for v in struct.unpack('<%dh'%n, data[pos:pos+2*n])]; pos+=2*n
        e=ev.setdefault(int(p[0]),{}); e[p[1]]=x; e['tau']=p[6].split()[0].split('=')[1]
    return ev
def fft(x):
    n=len(x)
    if n==1: return x
    even=fft(x[0::2]); odd=fft(x[1::2]); out=[0]*n
    for k in range(n//2):
        t=cmath.exp(-2j*math.pi*k/n)*odd[k]
        out[k]=even[k]+t; out[k+n//2]=even[k]-t
    return out
ev=load(); bytau={e['tau']:k for k,e in ev.items() if 'left' in e}
bands=int(8000/BAND); power=[0.0]*bands; cross=[0j]*bands; right=[0.0]*bands; count=0; t0=None
window=[0.5-0.5*math.cos(2*math.pi*i/N) for i in range(N)]
for line in open(D+'/'+LOG,errors='replace'):
    if '[pair] ambient: watch=' not in line: continue
    d=dict(x.split('=') for x in line.split('ambient: ')[1].split())
    t=float(d['watch'])
    if t0 is None: t0=t
    if not first<=t-t0<=last or d['tau'] not in bytau: continue
    e=ev[bytau[d['tau']]]
    # The middle of the piece, away from its edges.
    l=e['left'][1000:1000+N]; r=e['right'][1000:1000+N]
    if len(l)<N or len(r)<N: continue
    A=fft([complex(a*w) for a,w in zip(l,window)]); B=fft([complex(a*w) for a,w in zip(r,window)])
    for k in range(1,N//2):
        b=int(k*FS/N/BAND)
        if b>=bands: break
        power[b]+=abs(A[k])**2; right[b]+=abs(B[k])**2; cross[b]+=B[k]*A[k].conjugate()
    count+=1
print('%d sounds, second %.0f to %.0f'%(count,first,last))
top=max(power)+1e-20
print(' band Hz   left dB  right-left dB  agreement  time by phase (us, with the period that it repeats at)')
for b in range(1,bands):
    f=(b+0.5)*BAND; db=10*math.log10(power[b]/top+1e-12)
    co=abs(cross[b])/math.sqrt(power[b]*right[b]+1e-30)
    lag=-cmath.phase(cross[b])/(2*math.pi*f)*1e6
    mark='#'*max(0,int((db+40)/2))
    print('%5.0f-%-5.0f %6.1f %8.1f %10.2f   %+6.0f (period %4.0f) %s'%(b*BAND,(b+1)*BAND,db,10*math.log10(right[b]/(power[b]+1e-30)),co,lag,1e6/f,mark))
