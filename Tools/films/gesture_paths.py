"""Select brief, coherent hand movements, always in the original shot's clock."""
from dataclasses import dataclass
import hashlib
import math
import re
import struct


def length(a, b):
    return math.hypot(a[0]-b[0], a[1]-b[1])


def midpoint(a, b):
    return ((a[0]+b[0])*.5, (a[1]+b[1])*.5)


@dataclass(frozen=True)
class Hand:
    t: float
    cut: int
    side: int
    span: float
    confidence: float
    # Work in screen heights. The exported sheet uses image UVs.
    joint: tuple

    @property
    def wrist(self):
        return self.joint[0]

    @property
    def neck(self):
        return self.joint[2]

    @property
    def reach(self):
        x, y = self.wrist
        return x-self.neck[0], y-self.neck[1]


def hands(row, aspect):
    (t, cut, _), *people = row
    for person in people:
        if len(person) != 33 or any(not 0 <= q <= 1 for q in person):
            continue
        p = [(person[k]*aspect, person[k+1]) for k in range(0,33,3)]
        c = person[2::3]
        if min(c[2],c[3]) < .19:
            continue
        span = length(p[2],p[3])
        if not .067 < span < .75:
            continue
        neck = midpoint(p[2],p[3])
        face = p[0] if c[0] > .23 and length(p[0],neck)<span else (neck[0],neck[1]-span*.41)
        for side in (0,1):
            wrist, elbow, shoulder = p[6+side], p[4+side], p[2+side]
            if c[6+side]<.34 or c[4+side]<.22:
                continue
            if not .032 < wrist[0]/aspect < .968 or not .035 < wrist[1] < .95:
                continue
            if not span*.13 < length(elbow,wrist) < span*1.33:
                continue
            if length(shoulder,elbow)>span*1.39 or length(wrist,face)<span*.27:
                continue
            other = p[7-side] if c[7-side]>.4 and length(p[7-side],neck)<1.88*span else neck
            conf = c[6+side]*.7+c[4+side]*.3
            yield Hand(t,int(cut),side,span,conf,(wrist,elbow,neck,face,other))


def compatible(a, b):
    if a.cut != b.cut or a.side != b.side or not 0 < b.t-a.t <= .268:
        return None
    d = min(a.span,b.span)
    dt = min(1.65, (b.t-a.t)*8+.12)
    drift, move = length(a.neck,b.neck), length(a.reach,b.reach)
    zoom = abs(b.span-a.span)/d
    if zoom > .48 or drift > (.28*d+.019)*dt or move > (.76*d+.019)*dt:
        return None
    return (drift*2+move)/d+zoom+.12*(b.t-a.t)


def paths(rows, aspect):
    active = []
    for row in rows:
        t, cut, _ = row[0]
        samples = list(hands(row,aspect))
        edges = []
        for i, path in enumerate(active):
            for j, sample in enumerate(samples):
                cost = compatible(path[-1],sample)
                if cost is not None:
                    edges.append((cost,i,j))
        seen, taken = set(), set()
        for _, i, j in sorted(edges):
            if i in seen or j in taken:
                continue
            active[i].append(samples[j])
            taken.add(j)
            seen.add(i)
        live = []
        for path in active:
            if path[-1].cut != cut or t-path[-1].t >= .261:
                yield path
            else:
                live.append(path)
        active = live+[ [s] for j,s in enumerate(samples) if j not in taken ]
    yield from active


def damp(path):
    # A two-hand figure is one decision per take. Never collapse a ribbon
    # onto one wrist for a single missed measurement in the middle.
    samples = [i for i,h in enumerate(path) if h.joint[4] != h.neck]
    both = (len(samples) >= len(path)*.79 and samples[0]<=1 and samples[-1]>=len(path)-2
            and all(b-a<=2 and length(path[a].joint[4],path[b].joint[4])<1.05*path[a].span
                    for a,b in zip(samples,samples[1:])))
    other = []
    if both:
        for i, h in enumerate(path):
            if h.joint[4] != h.neck:
                other.append(h.joint[4])
            elif 0<i<len(path)-1:
                other.append(midpoint(path[i-1].joint[4],path[i+1].joint[4]))
            else:
                other.append(path[samples[0] if i==0 else samples[-1]].joint[4])
    # Keep the tip near each observed wrist even at a change of direction.
    for i, h in enumerate(path):
        prev, following = path[max(0,i-1)], path[min(i+1,len(path)-1)]
        values = []
        for index, (a,b,c) in enumerate(zip(prev.joint,h.joint,following.joint)):
            if index==4:
                if not both:
                    values.append(values[2])
                    continue
                a,b,c=other[max(0,i-1)],other[i],other[min(i+1,len(other)-1)]
            alpha = .14 if index==0 else .23
            if max(length(a,b),length(b,c)) > .7*h.span:
                alpha = .06
            values.append(tuple(b[k]+alpha*(a[k]+c[k]-2*b[k]) for k in (0,1)))
        yield Hand(h.t,h.cut,h.side,(prev.span+2*h.span+following.span)/4,h.confidence,tuple(values))


def score(path, aspect):
    duration = path[-1].t-path[0].t
    if len(path)<6 or duration<.61 or len(path)<duration*5.9:
        return 0
    n = len(path)
    mean = sum(h.span for h in path)/n
    conf = sum(h.confidence for h in path)/n
    if conf<.48:
        return 0
    heights = [(h.neck[1]-h.wrist[1])/h.span for h in path]
    if max(heights)<-.59:
        return 0
    # Reject camera pans, isolated glitches, hands in pockets and cuts.
    distances = [length(a.reach,b.reach) for a,b in zip(path,path[1:])]
    travel = sum(distances)
    xs, ys = zip(*(h.reach for h in path))
    breadth = math.hypot(max(xs)-min(xs),max(ys)-min(ys))
    if breadth<max(.058,.36*mean) or max(distances)>.54*travel:
        return 0
    if travel>breadth*(2.5+duration*.94):
        return 0
    centre = sum(abs(h.neck[0]/aspect-.5) for h in path)/n
    clarity = min(.34,mean)*3.5+min(1,breadth*4)+min(1,breadth/mean)
    return (conf+min(2.3,duration)*.55+clarity+min(.58,max(heights)*.37)-centre)*conf**.48


def select(data):
    aspect = data['width']/data['height']
    if not .35 < aspect < 4:
        raise ValueError('Unsupported source aspect')
    choices = []
    for chain in paths(data['points'],aspect):
        if len(chain)<6:
            continue
        smooth = list(damp(chain))
        # On long takes pick a real flourish rather than animating a whole
        # conversation. Windows start and finish on measured frames.
        for i in range(0,len(smooth)-5,6):
            part = [h for h in smooth[i:i+32] if h.t-smooth[i].t<=3.48]
            strength = score(part,aspect)
            if strength>=2.16:
                choices.append((strength,part))
            if part and part[-1]==smooth[-1] and i==0:
                break
    selected = []
    for _,part in sorted(choices,key=lambda pair:-pair[0]):
        if all(part[0].t>p[-1].t+5.5 or p[0].t>part[-1].t+5.5 for p in selected):
            selected.append(part)
    return sorted(selected,key=lambda p:p[0].t)


def publish(store, key, data, revision):
    groups = select(data)
    aspect = data['width']/data['height']
    binary = bytearray(struct.pack('<8sqqIf',f'RLGEST{revision:02d}'.encode(),*data['signature'],
                                   sum(map(len,groups)),aspect))
    for number, group in enumerate(groups,1):
        # A negative id indicates a right hand. Each event is isolated even
        # if a long take contains another gesture by the same dancer.
        code = number*(-1 if group[0].side else 1)
        for step in group:
            coords = [v for x,y in step.joint for v in (x/aspect,y)]
            binary.extend(struct.pack('<16f',step.t,group[0].t,group[-1].t,code,
                                      *coords,step.span,step.confidence))
    path = store/(key+'.bin')
    tmp = path.with_suffix('.partial')
    tmp.write_bytes(binary)
    tmp.replace(path)
    return '%d gestures, %.1fs' % (len(groups),sum(p[-1].t-p[0].t for p in groups))


def events(store, key, source):
    """Return original movie intervals, with a stamp for the sample cache."""
    if not re.fullmatch('[A-Za-z0-9_-]{4,64}',key):
        return [], None
    path=store/(key+'.bin')
    try:
        if path.is_symlink() or not 96<=path.stat().st_size<=4194304:
            return [], None
        raw=path.read_bytes()
        info=source.stat()
        header,size,ms,n,aspect=struct.unpack_from('<8sqqIf',raw)
        if (header!=b'RLGEST01' or (size,ms)!=(info.st_size,info.st_mtime_ns//1_000_000)
                or len(raw)!=32+64*n or not .35<aspect<4):
            return [], None
        groups=[]
        for row in struct.iter_unpack('<16f',raw[32:]):
            t,a,b=row[:3]
            if not (0<=a<=t<=b and .5<b-a<4):
                return [], None
            if t==a:
                groups.append((a,b))
        return groups,hashlib.sha256(raw).hexdigest()[:16]
    except (OSError,ValueError,struct.error):
        return [], None


def album_intervals(spans, groups):
    """Omit movements in footage removed by the edit decision list."""
    reachable=[]
    for left,right,speed,offset in spans:
        if not speed>0:
            continue
        for begin,end in groups:
            start=max(left,(begin-offset)/speed)
            stop=min(right,(end-offset)/speed)
            if stop-start>.47:
                reachable.append((start,stop))
    return sorted(reachable)


def authored_spans(key, duration):
    """Album seconds → source seconds, matching StageFilmFootage.
    Exclude held frames and the lighting break in Tunak.
    """
    if key == 'dakiti':
        segments = [(0, duration, 1., .256625)]
    elif key == 'tunak':
        speed, offset = .99998, -44.271+.00002*216
        fade = (250.5-offset)/speed
        stop = (250.5+(254.05-250.5)/.425-offset)/speed
        segments = [(2.706/.999974, 173., .999974, -2.706),
                    (216.4, fade, speed, offset),
                    (fade, stop, .425*speed, .425*offset+.575*250.5)]
    elif key == 'holi':
        segments = []
        # The film runs at 25 frames per 24 frames of the album cut.
        for a,b,s,y in [(0,21.28,27.404/21.28,0), (21.28,160.78,1,27.404),
                        (160.78,177.78,1/17,166.904), (177.78,181.28,1,167.904),
                        (181.28,189.28,1.99/8,171.404), (189.28,283.28,1,173.394),
                        (283.28,283.28+(259.5/.96-267.394)/.515,.515,267.394)]:
            segments.append((a,b,.96*s,.96*(y-s*a)))
    else:
        return []
    return [(a,min(b,duration),s,o) for a,b,s,o in segments if a<duration and a<b]
