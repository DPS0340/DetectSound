# Lists the stereo time of the app against the level of the sound at the iPhone.
# The level is the RMS of the left channel piece in dB (full scale = 0 dB).
# Use: python3 stereo_level.py <record folder> <log name>
import sys, struct, math
D=sys.argv[1]; LOG=sys.argv[2]
data=open(D+'/ambient.bin','rb').read(); pos=0; rms={}
for l in open(D+'/ambient.csv').read().split('\n')[1:]:
    if not l: continue
    p=l.split(','); n=int(p[4]); peak=float(p[5])
    if pos+2*n>len(data): break
    if p[1]=='left':
        x=struct.unpack('<%dh'%n, data[pos:pos+2*n])
        r=math.sqrt(sum(v*v for v in x)/n)*peak/32000
        rms[p[6].split()[0].split('=')[1]]=20*math.log10(r+1e-12)
    pos+=2*n
rows=[]
for line in open(D+'/'+LOG,errors='replace'):
    if '[pair] ambient: watch=' not in line: continue
    d=dict(x.split('=') for x in line.split('ambient: ')[1].split())
    if d['tau'] in rms and d['stereo']!='none': rows.append((rms[d['tau']], float(d['stereo']), float(d['top'])))
rows.sort()
print('%d sounds. Level at the iPhone in steps of 5 dB: count, share of stereo times from -150 to -80 us, middle of the stereo time'%len(rows))
lo=int(rows[0][0]//5*5)
while lo<=rows[-1][0]:
    part=[r for r in rows if lo<=r[0]<lo+5]
    if part:
        near=sum(1 for r in part if -150<=r[1]<=-80); st=sorted(r[1] for r in part)
        tops=len(set(int(r[2]//30) for r in part if -150<=r[1]<=-80))
        print('%4d to %4d dB: %3d sounds, %3.0f%% near -120 us (at %d different turns of 30 degrees), middle %+.0f us'%(lo,lo+5,len(part),100*near/len(part),tops,st[len(st)//2]))
    lo+=5
