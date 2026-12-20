"""Offline, shot-local focus envelopes. No identification or retained images."""
import math
from statistics import median


def cuts_for(frames):
    changes = [f[0][1] for f in frames]
    cuts = [0]
    for i in range(1, len(frames)):
        neighborhood = changes[max(0, i-6):i] + changes[i+1:i+7]
        if changes[i] > max(32, 1.78 * median(neighborhood)):
            cuts.append(i)
    cuts.append(len(frames))
    return cuts


def weight(face):
    x, y, h, confidence = face
    # Prioritize scale, then composition. A large profile in an outer
    # third can beat a small centered spectator.
    center = math.exp(-4.8*(x-.5)**2 - 2*(y-.41)**2)
    return h * (.35 + .65*confidence) * center


def shot(frames, start, stop, aspect=1.78, fps=25):
    gap_limit = max(5, round(fps*.4))
    tracks = []
    for i in range(start, stop):
        candidates = sorted(frames[i][1:], key=weight, reverse=True)
        for face in candidates:
            x, y, h, _ = face
            if weight(face) < .034:
                continue
            best, cost = None, 1.
            for track in tracks:
                last, (px, py, ph, _) = track[-1]
                gap = i - last
                if not 0 < gap <= gap_limit:
                    continue
                distance = math.hypot((x-px)*aspect, y-py)
                match = distance/(.84*ph + .425*gap/fps) + .65*abs(math.log(h/ph))
                if match < cost:
                    cost, best = match, track
            if best is None:
                tracks.append([(i, face)])
            else:
                best.append((i, face))
    # Rank continuous moments over single-frame detections. Fit each
    # position to its neighbors on both sides, never across an edit.
    slots = [[] for _ in range(stop-start)]
    for track in tracks:
        if len(track) == 1 and weight(track[0][1]) < .12:
            continue
        for i in range(max(start, track[0][0]-gap_limit+1), min(stop, track[-1][0]+gap_limit)):
            near = [(abs(j-i), f) for j, f in track if abs(j-i)<=gap_limit]
            if not near:
                continue
            gap = min(d for d, _ in near)
            weights = [math.exp(-d*d/(.0416*fps*fps)) for d, _ in near]
            a = [sum(w*f[k] for w, (_, f) in zip(weights, near))/sum(weights) for k in range(4)]
            x, y, h, _ = a
            hold = min(1., (gap_limit-gap)/(.24*fps))
            strength = min(1., max(0., (weight(a)-.033)/.065)) * hold
            score = weight(a) * hold * (1+.08*min(5,len(near)))
            slots[i-start].append((score, x, y, h, strength))
    selected = []
    for options in slots:
        pair = []
        for score, x, y, h, strength in sorted(options,reverse=True):
            if pair:
                if score < primary*.49 or abs(pair[0]-x) < max(.105, .55*pair[2]):
                    continue
                strength *= min(1., (score/primary-.49)*3)
            else:
                primary = score
            pair.extend((x,y,h,strength))
            if len(pair) == 8:
                break
        selected.append(pair+[0]*(8-len(pair)))

    # Ease the focus off before a different spectator wins a slot. Compare
    # both slots, since the same two dancers can trade places in the ranking.
    for i, pair in enumerate(selected):
        result = pair.copy()
        for slot in (0,4):
            x, y, h, strength = pair[slot:slot+4]
            if not strength:
                continue
            for j in range(max(i-5,0), min(i+6,len(selected))):
                gap = abs(j-i)
                if not gap:
                    continue
                match = 0.
                for k in (0,4):
                    u, v, size, power = selected[j][k:k+4]
                    if math.hypot((x-u)*aspect,y-v) < (.42+.16*gap)*max(h,size):
                        match = max(match,power)
                strength = min(strength, match+4.5*gap/fps)
            result[slot+3] = strength
        yield [round(v,5) for v in result]
