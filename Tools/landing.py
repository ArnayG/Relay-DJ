"""Place a drop or hook cue from the actual local master.

Use the measured bar grid as a starting point. The first full kick after a
build has different evidence from a vocal hook in an already loud mix.
Keep both possibilities, including the option to make no automatic claim.
"""
import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import plistlib
import sys
import numpy as np

from sections import BUILD, SECTION, key, ready, write
from check_grid_quality import nearest, peaks

DROPS = BUILD / "drops"
REVISION = 1
CHANNELS = ("bass", "kick", "drums", "mix", "vocals", "other")
LABELS = ["start","end","intro","outro","break","bridge","inst","solo","verse","chorus"]


def unit(x):
    return max(0., min(1., float(x)))


def energy_tracks(data, period):
    """Convert encoded tenth-decibel RMS into song-relative, integrated power."""
    db = np.stack([data[k] for k in CHANNELS], 0).astype(np.float64) * 0.1
    # References are robust to a loud transient or one quiet verse. Gate
    # very quiet separated channels relative to the actual mastered mix.
    ref = np.percentile(db, 92, axis=1)
    ref = np.maximum(ref, ref[3] - np.array([23,22,22,0,29,23]))
    a = 10 ** (np.clip(db - ref[:,None], -65, 5) * .1)
    c = np.pad(np.cumsum(a, axis=1), ((0,0),(1,0)))

    def rms(start, end):
        left = max(0, round(start*100))
        right = min(c.shape[1]-1, round(end*100))
        if left >= right:
            return np.zeros(len(CHANNELS))
        return np.sqrt(np.maximum(0., c[:, right]-c[:, left])/(right-left))
    return rms, a


def max_at(vec, time, offset=.07):
    a,b=max(0,round(100*(time-offset))), min(len(vec),round(100*(time+offset))+1)
    return float(np.max(vec[a:b])) if b>a else 0.


def local_bars(times, period, beats, bars, model):
    """Return observed starts, keeping None slots for disputed bar numbers.

    A fitted 4/4 clock can be displaced by a pickup or a live tempo change.
    Let an actual beat move the cue only if a bar detector agrees. With no
    measured pulse train, retain the original fit and measured-bar fallback.
    """
    times = np.asarray(times, dtype=float)
    bars = np.asarray(bars, dtype=float)
    beats = np.asarray(beats, dtype=float)
    down = nearest(bars, times)
    if len(beats) < 10 or (not len(bars) and not len(model)):
        return (times + np.where(abs(down) < .30*period, down, 0.)).tolist()
    pulse = nearest(beats, times)
    actual = times + pulse
    bar_error = np.minimum(abs(nearest(bars, actual)), abs(nearest(model, actual)))
    # A small deviation can be actual swing. Larger moves require stronger
    # evidence and must stay on the same beat even at high BPM.
    radius = min(.150, period*.38)
    ok = (abs(pulse) <= radius) & (bar_error <= np.where(abs(pulse) <= .055, .065, .045))
    return [float(t) if use else None for t, use in zip(actual, ok)]


def bar_map(period, grid, end, downbeats, confidence, pred, parts, beats=()):
    """Use measured bar times if consistent with the pulse, fit over holes."""
    length=period*4
    downbeats = np.array(downbeats, dtype=float)
    empirical=bool(len(downbeats)>=10 and confidence>=.45)
    total=max(0,int((end-grid)/length))
    events=[float(t['at']) for t in parts]
    # Verify the downbeat phase. An imperfect BPM fit can have good pulse
    # agreement and still mistake beat three for one.
    def support(o):
        times=grid+o*period+np.arange(total)*length
        if not len(times):
            return 0.
        k=np.mean([max_at(pred,t,min(.12,period*.21)) for t in times])
        b=np.mean([abs((t-grid-o*period+length*.5)%length-length*.5)<period*.22
                   for t in events[1:-1]]) if len(events)>2 else 0.
        return float(k+.28*b+(.15 if empirical and o==0 else .012 if o==0 else 0))
    offset=max(range(4),key=support)
    times=grid+offset*period+np.arange(total)*length
    return local_bars(times,period,beats,downbeats,peaks(pred))


def evidence(data, parts, fit):
    """One candidate per bar, supported by two independent timescales."""
    bpm=fit['bpm']
    if not 35 <= bpm <= 240:
        return []
    beat=60./bpm
    rms,power=energy_tracks(data,beat)
    end=power.shape[1]/100
    if end < beat*24:
        return []
    roles=data['role'].astype(np.float64)
    novelty=data['novelty'].astype(np.float64)
    db=data['downbeat'].astype(np.float64)
    grid=bar_map(beat,fit['grid'],end,fit.get('downbeats',[]),
                 fit.get("confidence",0.),db,parts,fit.get("beats",[]))
    split=np.array([t['at'] for t in parts])
    labels=[t['name'] for t in parts]
    start=np.flatnonzero(power[3]>.028)
    if not len(start):
        return []
    begin=start[0]/100
    out=[]
    for bar,t in enumerate(grid):
        if t is None or t < begin+max(5.,10*beat) or t>end-16*beat:
            continue
        def level(l,r):
            return rms(t+l*beat,t+r*beat)
        preLong=level(-16,-2)
        pre=level(-8,-.2)
        gap=level(-1.9,-.12)
        hit=level(-.07,.35)
        one=level(-.03,1.)
        short=level(0,4)
        middle=level(4,12)
        after=level(12,24)
        post=short*.37+middle*.42+after*.21

        # A sustained rhythm after the attack differentiates a release
        # from a one-beat fill, pickup or isolated snare.
        floor=min(float(short[3]),float(middle[3]),float(after[3]))
        pulse=min(.70*short[2]+.30*short[1],.70*middle[2]+.30*middle[1])
        if floor < .21 or post[3]<.32:
            continue
        change=post - (.63*pre+.37*preLong)
        lift=.42*change[0]+.25*change[1]+.18*change[2]+.15*change[3]
        pause=.39*(short[0]-gap[0])+.31*(short[1]-gap[1])+.3*(short[3]-gap[3])
        onset=.56*hit[1]+.24*hit[2]+.20*one[0]
        # Structure is evidence, not a metronome. Search only on a real
        # bar and allow the model to place a boundary near the first beat.
        l,h=round(100*(t+.8*beat)),round(100*(t+9*beat))
        pred=roles[:,l:h].mean(axis=1)
        match=int(np.argmin(abs(split-t)))
        dist=abs(split[match]-t)/beat
        proximity=unit(1.-dist/.79)
        lab=labels[match] if proximity>.1 else LABELS[int(pred.argmax())]
        peak=max_at(novelty,t,beat*.30)
        attach=max(proximity,unit(peak*3.))

        chorus=max(float(pred[9]),.86*proximity if lab=="chorus" else 0.)
        inst=max(float(pred[6]+pred[7]),proximity*.8 if lab in ("inst","solo") else 0.)
        verse=float(pred[8])
        weak=float(pred[1]+pred[3]+pred[4])
        boost=(.48*unit(lift/.55)+.20*unit(pause/.61)+.14*unit(change[0]/.45)
               +.09*unit(change[2]/.4)+.09*unit(change[3]/.27))
        prop=(t-begin)/(end-begin)
        early=.17*unit((.14-prop)/.12)
        late=.20*unit((prop-.44)/.33)+.28*unit((prop-.68)/.19)
        intro=.20*unit((.21-preLong[3])/.19)
        bass=unit((post[0]-.16)/.49)
        snap=unit(onset/.94)
        groove=unit((pulse-.18)/.45)
        alive=unit((floor-.28)/.50)
        chorus_score=.35*chorus+.21*attach+.13*alive+.07*groove+.08*bass+.08*boost+.08*snap
        score=(.34*boost+.14*attach+.11*snap+.09*groove+.08*bass+.07*alive
               +.15*inst+.11*chorus-.04*verse-.13*weak)

        shape=max(.04,float(proximity)) + min(.68,peak*3)
        defined=bool(post[0]>.34 and post[3]>.43 and onset>.33 and
                     floor>.30 and pulse>.31 and boost>.27 and
                     (lift>.13 or pause>.38) and (shape>.19 or boost>.69))
        hook=bool(attach>.39 and chorus>.50 and alive>.04)
        penalty=late+early+intro
        out.append(dict(at=t,bar=bar,name=lab,impact=float(score-penalty),
                        hookScore=float(chorus_score-.73*penalty),release=defined,
                        hook=hook,contrast=round(boost,3),attack=round(float(onset),3),
                        strength=round(attach,3),lift=round(float(lift),3),
                        peak=round(float(post[0]),3),rhythm=round(float(pulse),3)))
    return out


def decide(rows):
    drops=[r for r in rows if r['release'] and r['impact']>.49]
    hooks=[r for r in rows if r["hook"] and r['hookScore']>.47]
    def select(options,column,margin):
        if not options:
            return None
        strongest=max(r[column] for r in options)
        return min((r for r in options if r[column] >= strongest - margin),
                   key=lambda r:r['at'])
    d=select(drops,"impact",.072)
    h=select(hooks,"hookScore",.104)
    if d:
        # A mid-song bridge can bring the bass back just as strongly as
        # a real drop. Avoid burying the hook on tracks whose main groove
        # is already running through the chorus.
        later=h and d['at']>h['at']+25
        threshold=.66 if later else .56
        if d['name'] in ('bridge','break','outro','intro','verse') and later:
            threshold+=.12
        if d['impact']>=threshold or (not h and d['impact']>.53):
            return d,"drop"
    if h:
        return h,"hook"
    return None,"none"


def local_pulse(events, index):
    """Require eight consecutive, distinct subsequent pulses in real time.

    Prefer 12 beats, allowing a shorter clean run when the model switches
    subdivisions. An isolated double trigger cannot count as two good beats.
    """
    for n in (12, 8):
        if index+n >= len(events):
            continue
        delta = events[index+1:index+n+1] - events[index]
        slots = np.arange(1, n+1)
        period = float(np.median(delta/slots))
        if not .25 <= period <= 1.5:
            continue
        residual = abs(delta - slots*period)
        if max(residual) <= min(.060, .125*period):
            return period, n, round(float(max(residual))*1000)
    return None


def measure(lanes, period, at):
    """Absolute levels matter for sparse arrangements and stem leakage."""
    def db(signal, scale):
        return float(10*np.log10(max(1e-10, np.mean(np.square(signal*scale, dtype=np.float64)))))
    before, hit, body, tail = [], [], [], []
    for signal, scale, rate, origin in lanes:
        def window(left, right):
            a = max(0, round((at+left)*rate)-origin)
            b = min(len(signal), round((at+right)*rate)-origin)
            return db(signal[a:b], scale)
        before.append(window(-8*period, -.1*period))
        hit.append(window(-.02, .13))
        body.append(window(0., 8*period))
        tail.append(window(4*period, 8*period))
    return np.array([before, hit, body, tail])


def joint_bars(beats, bars, model):
    # Keep distinct roles for the three votes. Both Beat This! outputs
    # come from one detector. The downbeat from All-In-One is independent.
    bar_diff, model_diff = nearest(bars, beats), nearest(model, beats)
    joint = (abs(bar_diff) <= .055) & (abs(model_diff) <= .065)
    joint[joint] &= abs(bar_diff[joint]-model_diff[joint]) <= .070
    indices = np.flatnonzero(joint)
    spacings = Counter(map(int, np.diff(indices)))
    binary = spacings[4]+spacings[8]
    six = spacings[6] >= max(5, binary)
    return indices, spacings, six


def percussion_entries(data, parts, fit, beats, indices, lanes, floor):
    """Find a drum entrance when a separate bassline is absent or unchanged.

    Keep a drum entrance distinct from a drop. Require the actual attack to
    agree with the deck grid too, since a set edit can snap a saved cue.
    """
    if not fit.get("bpm") or fit.get("agreement", 0) < .9:
        return []
    step = 60/fit["bpm"]
    duration = fit["frames"]/44100
    bars = beats[indices]
    rows = []
    for i in indices:
        at = float(beats[i])
        phase = (at-fit["grid"]+2*step) % (4*step) - 2*step
        if abs(phase) > .040 or at < max(6., 8*step) or duration-at < 12*step:
            continue
        run = local_pulse(beats, i)
        if not run:
            continue
        period, count, error = run
        if (count < 12 or error > 35 or abs(period/step-1) > .01
                or at < 8*period or duration-at < 12*period):
            continue
        support = [n for n in (4,8,12) if abs(nearest(bars, at+n*period)) <= .055]
        if len(support) < 2:
            continue
        pre, hit, post, tail = measure(lanes, period, at)
        bass, drums, _, mix, kick = post-pre
        if (min(post[3],tail[3]) < floor or tail[3] < post[3]-3 or
                min(post[1],tail[1],hit[1]) < post[3]-8 or
                min(post[4],tail[4],hit[4]) < post[3]-10 or
                drums < 8 or kick < 10):
            continue
        part = next((p for p in parts if abs(p["at"]-at) <= .060), None)
        novelty = max_at(data["novelty"], at, .1)
        rise = dict(bass=round(float(bass),1), drums=round(float(drums),1),
                    kick=round(float(kick),1), mix=round(float(mix),1))
        if part:
            if (part["name"] not in ("intro","verse","chorus","inst","solo")
                    or novelty < .18 or mix < 3):
                continue
            length = 12
        else:
            # With no structural event, require a high-confidence deck clock
            # and four entire bars of new kicks, including the last bar.
            if (fit.get("confidence",0) < .75 or support[:2] != [4,8]
                    or kick < 20 or drums < 10 or mix < 1 or i+16 >= len(beats)
                    or duration-at < 16*period
                    or max(abs(beats[i:i+17]-at-period*np.arange(17))) > .040):
                continue
            length = 16

        # Test the 38–156 Hz drum channel for a succession of attacks.
        # A crash, a sustained sub note and off-beat drums fail this test.
        def rms(signal, start, end):
            samples = signal[max(0,round(100*start)):round(100*end)]
            return 10*np.log10(max(1e-10, np.mean(samples*samples))) if len(samples) else -100.
        signal = lanes[4][0]
        hits = []
        for t in at + np.arange(length)*period:
            level = rms(signal,t-.03,t+.11)
            hits.append(level >= max(post[3]-11, rms(signal,t-.4*period,t-.1*period)+3))
        if part:
            if not (hits[0] and hits[4] and hits[8] and sum(hits) >= 4):
                continue
        else:
            # A continuous bassline can mask the average lift. Require an
            # audible change in the actual mix on the beats of both halves.
            if not all(hits):
                continue
            onsets = [rms(lanes[3][0],t-.03,t+.11) for t in at+period*np.arange(-8,16)]
            lift = min(np.median(onsets[8:16]),np.median(onsets[16:])) - np.median(onsets[:8])
            if lift < 3:
                continue
            rise["onbeat_mix"] = round(float(lift),1)
        rows.append(dict(at=at, kind="entry", section=part["name"] if part else None,
                         section_offset_ms=round(1000*(at-part["at"])) if part else None,
                         local_bpm=round(60/period,2), next_beats=count, max_error_ms=error,
                         bar_offsets=support, kick_hits=int(sum(hits)), novelty=round(novelty,3),
                         rise_db=rise,
                         rank=round(.05*min(mix,6)+.04*min(drums,12)-.55*at/duration,3),
                         period=period))
    return rows


def local_candidates(data, parts, fit):
    """Recover a time-only marker, never a new BPM, on a short stable passage.

    Require an observed beat, two bar detectors and a clean pulse run.
    Only a sustained four-bar kick return can stand in for a section change.
    """
    beats = np.asarray(fit.get("beats", []), dtype=float)
    bars = np.asarray(fit.get("downbeats", []), dtype=float)
    duration = fit["frames"]/44100
    for events in (beats, bars):
        if (events.ndim != 1 or len(events)<2 or not np.isfinite(events).all() or
                events[0]<0 or events[-1]>=duration or np.any(np.diff(events)<=0)):
            return []
    indices, _, six = joint_bars(beats, bars, peaks(data["downbeat"]))
    if len(indices)<2:
        return []
    rows = []
    times = beats[indices]
    raw = [(10**(data[k].astype(np.float64)/200.), 1, 100, 0)
           for k in ("bass","drums","vocals","mix","kick")]
    floor = max(-55., float(np.percentile(data["mix"], 90))*.1-16)
    for section in parts:
        name = section["name"]
        if name not in ("intro", "verse", "chorus", "inst", "solo"):
            continue
        k = int(np.argmin(abs(times-section["at"])))
        at = float(times[k])
        if abs(at-section["at"]) > .100:
            continue
        run = local_pulse(beats, indices[k])
        if not run:
            continue
        period, count, error = run
        if at < max(6., 8*period) or duration-at < 12*period:
            continue
        support = [n for n in ((6, 12) if six else (4, 8, 12)) if n <= count and
                   abs(nearest(times, at+n*period)) <= .065]
        if not support:
            continue
        pre, hit, post, tail = measure(raw, period, at)
        if post[3] < floor or tail[3] < floor:
            continue
        bass, drums, _, mix, kick = post-pre
        # A zero-energy instrument can gain 30 dB and still be inaudible.
        # Require absolute audibility relative to the same mix, an attack,
        # and an actual rhythm in the second half of the measured window.
        groove = (min(post[0], tail[0]) >= post[3]-17 and
                  min(post[1], tail[1]) >= post[3]-15 and
                  hit[1] >= post[3]-11 and hit[4] >= post[3]-14 and
                  tail[3] >= post[3]-4)
        release = (groove and max(bass, drums) >= 4 and min(bass, drums) >= -1.8
                   and mix >= 1 and max(drums,kick) >= 1)
        hook = name=="chorus" and post[2] >= post[3]-13 and tail[2] >= post[3]-16
        if not (release or hook):
            continue
        begin, end = round(100*(at+.5*period)), round(100*(at+8*period))
        chorus = float(np.mean(data["role"][9, begin:end], dtype=np.float64))
        novelty = max_at(data["novelty"], at, .1)
        opening = six or name in ("intro", "verse") or at < 20*period
        kind = ("entry" if opening else "drop") if release else "hook"
        rank = (float(release)*2 + .04*min(max(bass, drums), 10)
                + .05*min(mix, 6) + .25*hook - .55*at/duration)
        rows.append(dict(at=at, kind=kind, section=name, local_bpm=round(60/period, 2),
                         chorus=round(chorus, 3), novelty=round(novelty, 3),
                         next_beats=count, max_error_ms=error, bar_offsets=support,
                         section_offset_ms=round(1000*(at-section["at"])),
                         rise_db=dict(bass=round(float(bass),1), drums=round(float(drums),1),
                                      mix=round(float(mix),1)), rank=round(rank, 3), period=period))
    if not six and not local_choice(rows):
        rows.extend(percussion_entries(data, parts, fit, beats, indices, raw, floor))
    return rows


def local_choice(rows):
    """Prefer a distinct rhythm return, otherwise the first clear chorus.

    A candidate must have a tight boundary and corroboration beyond its
    opening pulse. Never promote a section label alone to a usable cue.
    """
    qualified = []
    for row in rows:
        offset = row["section_offset_ms"]
        boundary = abs(offset)<=60 if offset is not None else row.get("kick_hits")==16
        if not boundary or row["max_error_ms"]>45:
            continue
        if row["next_beats"]<12 and (len(row["bar_offsets"])<2 or row["max_error_ms"]>30):
            continue
        rise = row["rise_db"]
        if row["kind"]=="hook":
            if row["chorus"]<.50 or (row["chorus"]<.60 and row["novelty"]<.18):
                continue
            contrast = row["chorus"]
        else:
            if max(rise["bass"],rise["drums"])<6 or max(rise["mix"],rise.get("onbeat_mix",0))<1.5:
                continue
            contrast = unit(max(rise["bass"],rise["drums"])/12)
        quality = (.55 + .09*unit(len(row["bar_offsets"])/2)
                   + .08*unit(1-row["max_error_ms"]/60) + .08*contrast)
        qualified.append(dict(row, score=round(quality, 4)))
    releases = [r for r in qualified if r["kind"]!="hook"]
    if releases:
        return max(releases, key=lambda r:r["rank"])
    return min(qualified, key=lambda r:r["at"], default=None)


def local_result(data, parts, fit):
    if not fit.get("beatDigest"):
        return None
    row = local_choice(local_candidates(data, parts, fit))
    if row:
        return dict(kind=row["kind"], at=row["at"], section=row["section"], score=row["score"],
                    localPeriod=row["period"], localBeats=row["next_beats"],
                    localErrorMS=row["max_error_ms"])
    return None


def read_inputs(path):
    index=key(path)
    meta=json.loads((SECTION/(index+'.json')).read_text())
    base=plistlib.loads((BUILD/'analysis-v1'/(index+'.plist')).read_bytes())
    st=path.stat()
    if (meta['file']!=index or meta['size']!=st.st_size or st.st_mtime!=meta['modified']
            or meta['frames']!=base['frames'] or meta['rate']!=44100):
        raise ValueError("stale or incompatible structural features")
    fit=base
    fitted=BUILD/'phrases'/(index+'.json')
    if fitted.is_file():
        test=json.loads(fitted.read_text())
        if test['nativeStamp']==base['stamp'] and test['frames']==meta['frames'] and test["size"]==st.st_size:
            fit=test
    return meta,fit


def locate(path, save=True, verbose=False):
    meta, fit=read_inputs(path)
    digest=meta['file']
    spec=dict(version=REVISION, file=digest, modified=meta['modified'], rate=44100,
              size=meta['size'],frames=meta['frames'], sectionDigest=meta['digest'],
              beatDigest=fit.get('beatDigest',''), bpm=fit['bpm'],grid=fit['grid'])
    source=SECTION/(digest+'.npz')
    if hashlib.sha256(source.read_bytes()).hexdigest()!=meta['digest']:
        raise ValueError("modified feature data")
    with np.load(source, allow_pickle=False) as data:
        if data['labels'].tolist()!=LABELS:
            raise ValueError("unexpected model labels")
        features={k:data[k] for k in data.files}
        if any(not np.isfinite(vec).all() for c,vec in features.items() if c!='labels'):
            raise ValueError('bad features')
        rows=evidence(features,meta['parts'],fit)
    best,mode=decide(rows)
    if verbose:
        for r in sorted(rows,key=lambda r: max(r['impact'],r['hookScore'] if r['hook'] else 0),reverse=True)[:7]:
            print("%7.2f %7s %s %.2f %.2f lift %5.2f hit %.2f bass %.2f novelty %.2f" %
                  (r['at'],r['name'],("D" if r['release'] else "h" if r['hook'] else "-"),
                   r['impact'],r['hookScore'],r['lift'],r['attack'],r['peak'],r['strength']))

    result=dict(spec,kind=mode,at=None,score=0.,section=None)
    if best:
        result.update(at=round(best['at'],6), section=best['name'],
                      score=round(unit(best['impact' if mode=='drop' else 'hookScore']),4))
    elif fallback := local_result(features, meta["parts"], fit):
        result.update(fallback)
    if save:
        # Cue banks use this mtime as a revision. Avoid triggering a full
        # native decode for each unchanged track every time a song is added.
        path = DROPS/(digest+'.json')
        try:
            prior = json.loads(path.read_bytes())
        except (OSError, ValueError):
            prior = None
        if prior != result:
            write(path,result)
    return result


def run(args):
    songs=args.files or [Path(f) for f in json.loads((BUILD/'hot-cues.json').read_text())
                         if f.startswith('/') and Path(f).is_file()]
    complete=0
    failed=0
    kinds={k:0 for k in ('drop','entry','hook','none')}
    for path in songs:
        if args.contains and not any(v.lower() in path.name.lower() for v in args.contains):
            continue
        if not (SECTION/(key(path)+'.json')).exists():
            continue
        ready()
        try:
            ans=locate(path,save=not args.dry_run,verbose=args.verbose)
        except (ValueError, KeyError, OSError, plistlib.InvalidFileException) as exc:
            failed+=1
            print("Failed",path.name,exc,file=sys.stderr)
            continue
        print(f"{path.name[:50]} | {ans['kind']} {ans['at']} {ans['section']} ({ans['score']:.2f})",flush=True)
        complete+=1
        kinds[ans['kind']]+=1
    print(f"Scanned {complete} / {len(songs)} • {kinds} • {failed} errors")
    return 1 if failed else 0


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--dry-run',action='store_true')
    parser.add_argument('--verbose',action='store_true')
    parser.add_argument('--contains',action='append',default=[])
    parser.add_argument('files',nargs='*',type=Path)
    sys.exit(run(parser.parse_args()))
