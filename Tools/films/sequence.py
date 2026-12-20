"""Choose the longest forward screening of acoustically verified edits.

The proof of the soundtrack match stays intact in spans. A repeated hook
can point at a shot already used earlier. A screening may trim that shot or
leave it for lighting. It must never invent a clock or play the film twice.
"""


def forward(spans):
    # One best path per last edit is sufficient. Its right endpoint is
    # unchanged by trimming the beginning, so all future costs are equal.
    paths = [(0., float('-inf'), [])]
    for a, b, rate, offset in spans:
        best = None
        for score, end, path in paths:
            start = a if rate*a+offset >= end else (end-offset)/rate
            if b-start < min(b-a, 1.5)-1.e-7:
                continue
            # Prefer a continuous passage over multiple tiny scraps.
            value = score+b-start-.20
            if best is None or value > best[0]:
                best = value, rate*b+offset, path+[[start,b,rate,offset]]
        if best:
            paths.append(best)
    return max(paths, key=lambda step:step[0])[2]


def screen(cut):
    return cut.get('screenSpans', cut['spans'])


def duration(spans):
    return sum(b-a for a,b,_,_ in spans)


def set_screen(cut):
    chosen = forward(cut['spans'])
    if not chosen:
        raise ValueError('No verified pictures to screen')
    if chosen == cut['spans']:
        cut.pop('screenSpans', None)
    else:
        cut['screenSpans'] = chosen
