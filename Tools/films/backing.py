"""Recover a chronological edit when several choruses sound alike.

An isolated fingerprint cannot disambiguate a reprise. First find plausible
clocks over long sections. Then compare the *same* short passage under each
of those clocks. Keep a path that advances on both timelines. This is all
off-line, before analysis of the camera or publication to the stage.
"""
from math import ceil
from statistics import median

from sequence import duration
from spectral import HZ, matches
from verify import inspect, residual


def clocks(votes, rate):
    """Require repeated global matches at the same delay across >=18 s."""
    groups=[]
    for pos,delay,q in sorted((t,v-rate*t,q) for t,v,q in votes if q>=.38):
        group=next((g for g in groups if abs(g[0][1]-delay)<.034),None)
        if group is None:
            group=[]
            groups.append(group)
        group.append((pos,delay,q))
    for group in sorted(groups,key=len,reverse=True)[:10]:
        if (len(group)<5 or group[-1][0]-group[0][0]<18
                or median(q for _,_,q in group)<.45):
            continue
        yield round(median(b for _,b,_ in group),6),[p for p,_,_ in group]


def candidates(x,y,seconds,length,rate,votes,step):
    for delay,proof in clocks(votes,rate):
        first=max(0.,-delay/rate)
        end=min(seconds,(length-delay)/rate)
        if end-first<15:continue
        points=[]
        for j in range(ceil(first/step),int(end/step)):
            t=(j+.5)*step
            hit=residual(x,y,t,rate,delay)
            if hit and abs(hit[1])<32 and hit[2]>=.41:
                points.append((j,hit[2]))
        if len(points)<7:continue
        # Local dropouts such as a crowd shout can be bridged between
        # good witnesses. Never bridge a missing section of the backing.
        hits=dict(points)
        for j in range(max(0,points[0][0]-2),points[-1][0]+3):
            lo=max(first,j*step)
            hi=min(end,(j+1)*step)
            if hi-lo<=.0001:continue
            near=min(abs(k-j) for k in hits)
            if near>2:continue
            dist=min(abs((j+.5)*step-t) for t in proof)
            if dist>14:continue
            q=hits.get(j,.28)
            # Favour a unique global witness over a weakly related hook.
            weight=(q+.22*max(0.,1-dist/5)-.07*near)*(hi-lo)
            yield (lo,hi,rate,delay),weight


def chain(cells):
    """Dynamic programming with a cost for changing source clocks."""
    nodes=[]
    for cell,weight in sorted(cells):
        a,b,rate,shift=cell
        value,parent=weight,None
        for idx,(prev,score,_,end) in enumerate(nodes):
            if prev[1]>a or end>rate*a+shift+1.e-7:continue
            penalty=0. if prev[2:]==cell[2:] and prev[1]==a else 1.4
            if score+weight-penalty>value:
                value,parent=score+weight-penalty,idx
        nodes.append((cell,value,parent,rate*b+shift))
    if not nodes:return []
    index=max(range(len(nodes)),key=lambda k:nodes[k][1])
    result=[]
    while index is not None:
        (a,b,rate,shift),_,index,_=nodes[index]
        if result and result[-1][0]==b and result[-1][2:]==[rate,shift]:
            result[-1][0]=a
        else:
            result.append([a,b,rate,shift])
    return [s for s in reversed(result) if s[1]-s[0]>=10.]


def witnessed_edges(x,y,spans):
    """Remove unconfirmed handles around a chorus, preserving interior gaps."""
    result=[]
    for a,b,rate,shift in spans:
        def supported(t):
            hit=residual(x,y,t,rate,shift)
            return hit and hit[2]>=.41 and abs(hit[1])<32
        while b>a and not supported(a+.75):a+=1.5
        while b>a and not supported(b-.75):b-=1.5
        if b-a>=10:result.append([a,b,rate,shift])
    return result


def qualify(x,y,seconds,rate,votes,spans):
    spans=[s for s in spans if sum(s[0]<=t<=s[1] and abs(t*rate+s[3]-v)<.034
                and q>=.38 for t,v,q in votes)>=3]
    coverage=duration(spans)/seconds
    if coverage<.60:return
    stats=inspect(x,y,spans)
    if (not stats['passed'] or stats['measured']<10 or
            stats['measured']<.65*stats['checked'] or stats['p90MS']>=30):return
    # Check each edit on its own too. A long, identical opening cannot
    # serve as evidence for a mismatched second half.
    for a,b,_,_ in spans:
        section=[q>=.41 and abs(err)<32 for t,err,q in stats['points'] if a<=t<=b]
        if not section or sum(section)<.55*len(section):return
    quality=median(q for _,ms,q in stats['points'] if q>=.41 and abs(ms)<32)
    return (spans,round(coverage,4),round(quality,4),''),'chronological',stats


def recover(x,y,seconds,length,rate=1.):
    """Propose a timing proof. Return nothing for an unconvincing match."""
    if not .89<=rate<=1.11 or min(seconds,length)<40:return
    # Seven-second global votes, 3.6 s local fits and fresh positions for
    # the final verification. Neither title nor tempo is a timing witness.
    votes=matches(x,y,rate,7,3)
    spans=chain(candidates(x,y,seconds,length,rate,votes,1.5))
    outcome=qualify(x,y,seconds,rate,votes,spans)
    if outcome or duration(spans)<.60*seconds:return outcome
    # An interior crowd roar can sit between two reliable clock readings.
    # Applause at a boundary has evidence on one side only. Trim to the
    # last local witness, then require the same checks on the shorter cut.
    trimmed=witnessed_edges(x,y,spans)
    if trimmed==spans:return
    outcome=qualify(x,y,seconds,rate,votes,trimmed)
    if not outcome:return
    # Extra staggered observations for the new endpoints. Do not accept
    # an edit just because the shorter cut moved the verification grid.
    total=matched=0
    for a,b,r,d in outcome[0][0]:
        samples=[residual(x,y,a+2.3125+k*2.425,r,d) for k in range(int((b-a-4)/2.425))]
        hits=sum(1 for hit in samples if hit and hit[2]>=.41 and abs(hit[1])<32)
        if not samples or hits<.55*len(samples):return
        total+=len(samples)
        matched+=hits
    if matched>=.65*total:
        outcome[2].update(edgeChecked=total,edgeMeasured=matched)
        return outcome
