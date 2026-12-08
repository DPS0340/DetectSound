import struct, sys, math
D=sys.argv[1]
def load():
    data=open(D+'/ambient.bin','rb').read(); pos=0; ev={}
    for l in open(D+'/ambient.csv').read().split('\n')[1:]:
        if not l: continue
        p=l.split(','); n=int(p[4]); peak=float(p[5])
        if pos+2*n>len(data): break
        x=[v*peak/32000 for v in struct.unpack('<%dh'%n, data[pos:pos+2*n])]; pos+=2*n
        e=ev.setdefault(int(p[0]),{}); e[p[1]]=x; e[p[1]+'_start']=float(p[2]); e['notes']=p[6]
    return ev
def env(x,w=8):
    a=[abs(v) for v in x]; out=[]; s=0
    for i,v in enumerate(a):
        s+=v
        if i>=w: s-=a[i-w]
        out.append(s/w)
    return out
def onsets(x, gap=1600):
    # places where the level jumps: the mean of the next 2 ms is 6 times the mean of the 20 ms before
    e=env(x,32); res=[]; i=400
    while i<len(x)-200:
        before=sum(e[i-320:i-16:16])/19+1e-9
        if e[i+32]>6*before and e[i+32]>0.1*max(e):
            # first sample above a quarter of the local peak
            pk=max(abs(v) for v in x[i:i+64]); j=i-16
            while abs(x[j])<0.25*pk: j+=1
            res.append(j); i=j+gap
        else: i+=4
    return res
if __name__=='__main__':
    ev=load(); print(len(ev),'sounds')
    for k in sorted(ev):
        e=ev[k]; 
        if 'left' not in e: continue
        ol=onsets(e['left']); ow=onsets(e['watch'])
        pk=max(abs(v) for v in e['left'])
        if ol or ow: print(k, e['notes'], 'left peak %.4f'%pk, 'onsets left',ol,'watch',ow)
