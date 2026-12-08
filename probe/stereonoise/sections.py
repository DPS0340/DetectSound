import sys
# Counts right and wrong stereo times of the quiet speech test by section.
# Use: gates.py <replay output> [dB above the background]
R='/Users/lee/programming/DetectSound/DetectSound/recordings/2026-12-08-quiet-speech'
rep=[]; head=None
for l in open(sys.argv[1]):
    p=l.split()
    if head is None: head=p; continue
    rep.append(p)
above=float(sys.argv[2]) if len(sys.argv)>2 else 6
sections=[l.split() for l in open(R+'/sections.txt') if not l.startswith('#')]
print('right/wrong/other (right = within 60 us of +334, wrong = within 60 us of -275); level limit: background + %.0f dB' % above)
print('section sounds over | '+' | '.join(head[3:]))
tot={}
for name,a,b in sections:
    rows=[r for r in rep if float(a)<=float(r[0])<=float(b)]
    ok=[r for r in rows if r[2]!='none' and float(r[1])>=float(r[2])+above]
    text='-%s dB  %2d %2d' % (name,len(rows),len(ok))
    for c in range(3,len(head)):
        use=rows if c==3 else ok
        v=[float(r[c]) for r in use if r[c]!='none']
        g=sum(1 for x in v if abs(x-334)<=60); w=sum(1 for x in v if abs(x+275)<=60)
        text+=' | %2d/%2d/%2d' % (g,w,len(v)-g-w)
        if int(name)>=30:
            t=tot.setdefault(c,[0,0,0]); t[0]+=g; t[1]+=w; t[2]+=len(v)-g-w
    print(text)
print('sum of the quiet three     | '+' | '.join('%2d/%2d/%2d' % tuple(tot[c]) for c in range(3,len(head))))
