import math, random
R=random.Random(1)
c=343.0; b=0.126; sp=150e-6
def inv(A):
    n=len(A); M=[row[:]+[1.0 if i==j else 0.0 for j in range(n)] for i,row in enumerate(A)]
    for i in range(n):
        piv=max(range(i,n),key=lambda r:abs(M[r][i]))
        if abs(M[piv][i])<1e-300: return None
        M[i],M[piv]=M[piv],M[i]; d=M[i][i]; M[i]=[x/d for x in M[i]]
        for r in range(n):
            if r!=i and M[r][i]!=0.0:
                f=M[r][i]; M[r]=[x-f*y for x,y in zip(M[r],M[i])]
    return [row[n:] for row in M]
def geom(K=5):
    reach=R.uniform(.25,.6); be=R.uniform(0,2*math.pi); a=R.uniform(0,2*math.pi); al=[]
    while len(al)<K:
        x=R.uniform(0,2*math.pi)
        if all(abs((x-y+math.pi)%(2*math.pi)-math.pi)>=math.radians(25) for y in al): al.append(x)
    return (reach*math.cos(be),reach*math.sin(be)),a,al
def cov(p,a,al,ss,n):
    K=len(al); P=4+K; F=[[0.0]*P for _ in range(P)]
    # scale: place in cm-equivalent units keeps the matrix well conditioned
    for _ in range(n):
        k=R.randrange(K); t=R.uniform(0,180)
        u=(math.cos(al[k]),math.sin(al[k])); up=(-u[1],u[0])
        j=[0.0]*P; j[0]=-u[0]/c/sp; j[1]=-u[1]/c/sp; j[2]=1e-3/sp; j[3]=1e-3*(t/180.0)/sp; j[4+k]=-(p[0]*up[0]+p[1]*up[1])/c/sp
        for x in range(P):
            if j[x]:
                for y in range(P): F[x][y]+=j[x]*j[y]
        if ss is not None:
            g=-(b/c)*math.sin(al[k]-a)/ss; F[4+k][4+k]+=g*g
    if ss is None:   # directions known: drop them
        F=[row[:4] for row in F[:4]]
    C=inv(F)
    return None if C is None else (C[0][0],C[0][1],C[1][1])
def sample(C):
    a,bb,d=C
    if a<=0 or d<=0: return None
    l1=math.sqrt(a); l2=bb/l1; q=d-l2*l2
    if q<0: return None
    l3=math.sqrt(q); z1=R.gauss(0,1); z2=R.gauss(0,1)
    return math.hypot(l1*z1,l2*z1+l3*z2)*100, math.sqrt(a+d)*100
def med(v,q=.5):
    v=sorted(v); return v[int(q*(len(v)-1))]
for name,ss in (("15",15e-6),("50",50e-6),("100",100e-6),("150",150e-6),("none (directions known)",None)):
    for n in (50,57):
        e=[];r=[]
        for _ in range(3000):
            p,a,al=geom(); C=cov(p,a,al,ss,n)
            if C is None: continue
            s=sample(C)
            if s: e.append(s[0]); r.append(s[1])
        print("stereo %s us, %d sounds: median error at the bound %.1f cm, 90 pct %.1f cm, median rms %.1f cm (%d scenes)"%(name,n,med(e),med(e,.9),med(r),len(e)))
