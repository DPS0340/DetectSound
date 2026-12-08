# Scores the choices of the replay tool against the truth of the record of
# 2026-12-08-truth: the Mac is on the right side of the long axis of the
# iPhone (plus degrees from the top end), the user on the left side.
# Use: DECISIONS=1 place <log> | truth_score.py <record folder>
import sys
R=sys.argv[1]
sections=[l.split() for l in open(R+'/sections.txt') if not l.startswith('#')]
def part(t):
    for n,a,b,c in sections:
        if a!='none' and float(a)-0.01<=t<=float(b)+0.01: return n
    return None
tot={}
for l in sys.stdin:
    if not l.startswith('decision'):
        if 'place' in l or 'moved' in l or 'new start' in l: print('   '+l.strip()[:190])
        continue
    _,t,deg,sure,origin=l.split()
    n=part(float(t))
    if n is None or n.endswith('gap') or n.startswith('move') or n=='end': continue
    phase=n[:2]; kind='user' if 'user' in n else 'Mac'
    if sure=='both': res='both'+(' alone' if origin=='alone-none' else '')
    else:
        right=(float(deg)>0)==(kind=='Mac')
        res=('right' if right else 'wrong')+' '+origin
    k=(phase,kind); tot.setdefault(k,{}); tot[k][res]=tot[k].get(res,0)+1
print()
for k in sorted(tot): print(k[0],'%-4s' % k[1], ', '.join('%s %d' % (r,c) for r,c in sorted(tot[k].items())))
