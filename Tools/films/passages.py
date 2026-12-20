"""Recover individual projector lines without certifying an entire lyric sheet.

Run with the stem Python environment. Reads local vocal scores, text and
clocks only. The default prints aggregate diagnostics and publishes nothing.
"""
import argparse
from collections import Counter, defaultdict, namedtuple
import os
from pathlib import Path
from statistics import median
import sys

sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import indic_timing as indic
import phrase_timing as phrases
import refine_lyrics as timing
import recover_indic as recovery
import sung_words

_Event=namedtuple('_Event','text s e')


def anchors(reference, heard, centre):
    """Count disjoint, distinctive sounds from the independent stem decoder."""
    choices=[]
    for n in (3,4):
        evidence=heard.windows(n)
        for key, starts in reference.windows(n).items():
            targets=evidence.get(key,())
            if '#' in key or len(set(key))<3 or len(starts)>4 or len(targets)>12:
                continue
            for i in starts:
                for j in targets:
                    d=heard.time[j]-reference.time[i]
                    if abs(d-centre)<1.2:
                        choices.append((i,j,key,d))
    if not choices:return []
    peak=median(d for _,_,_,d in choices)
    source=set()
    target=set()
    selected=[]
    for i,j,key,d in sorted(choices,key=lambda x:(abs(x[3]-peak),-len(x[2]))):
        a=range(i,i+len(key))
        b=range(j,j+len(key))
        if abs(d-peak)>.43 or not source.isdisjoint(a) or not target.isdisjoint(b):
            continue
        source.update(a)
        target.update(b)
        selected.append((i,key,d))
    return selected


def passages(lines,ref,sounds,sources,voice,duration):
    if not (12<=len(lines)<=240 and 35<=len(ref)<=1800 and sounds and voice.x):
        return
    stream=indic.Stream(ref)
    if len(stream.text)>10000:return
    guides=[indic.Stream(words) for words in (sounds,sources.get('VOCALS'),sources.get('MIX')) if words]
    estimate=phrases.locate(stream,guides)
    centre=estimate['phoneticOffset'] if estimate else 0.
    observed=anchors(stream,guides[0],centre)
    if len({key for _,key,_ in observed})<8:return
    delta=median(d for _,_,d in observed)
    mad=median(abs(d-delta) for _,_,d in observed)
    if mad>.22 or abs(delta-centre)>.35:return
    local=defaultdict(list)
    for pos,_,d in observed:
        local[ref[stream.index[pos]].line].append(d)
    if len(local)<6:return
    # The word stream can repeat a hook across editions. Require different
    # lines over separated passages and a consistent clock in both halves.
    keys=[''.join(stream.keys[line.left:line.right]) for line in lines]
    votes=[phrases.evidence(lines,ref,keys,guide,delta) for guide in guides]
    direct,weak=votes[0]
    supported=set().union(*(hits for hits,_ in votes))
    if len({keys[j] for j in direct})<6:return
    ordered=sorted(j for j in local if j in direct and len(keys[j])>=6)
    if len(ordered)<5 or len({keys[j] for j in ordered})<5:return
    times=[lines[j].t for j in ordered]
    if times[-1]-times[0]<max(24,duration*.30):return
    mid=(times[0]+times[-1])/2
    early=[median(local[j]) for j in ordered if lines[j].t<mid]
    late=[median(local[j]) for j in ordered if lines[j].t>=mid]
    if min(len(early),len(late))<2 or abs(median(early)-median(late))>.29:return
    shifts={}
    for j in sorted(supported & weak):
        if len(keys[j])<6 or (j not in direct and j not in local):continue
        if not any(abs(lines[k].t-lines[j].t)<=13 for k in ordered):continue
        # No filling in a chorus, extrapolating a missing verse or assuming
        # that matching duration proves the words. Check each vocal window.
        shift=delta if j not in local else .5*(delta+median(local[j]))
        row=ref[lines[j].left:lines[j].right]
        if sum(voice.around(w.t+shift,w.end+shift)>=.35 for w in row)<len(row)*.7:continue
        shifts[j]=shift
    if len(shifts)<5:return
    local_hits=timing.merged(ref,sources,voice,shifts)
    hits={k:(obs,False,1) for k,(obs,_,context) in local_hits.items() if context and obs.conf>=.55
          and ref[k].line in shifts and abs(obs.t-ref[k].t-shifts[ref[k].line])<.38}
    words,rows=timing.render(lines,ref,shifts,hits,duration,voice)
    if len(rows)<5 or len(words)<20:return
    for word in words:
        word['confidence']=min(.72,word['confidence'])
        if word['timing']=='anchor':word['timing']='estimated'
    for row in rows:
        row.pop('text',None)
        row['confidence']=min(.72,row['confidence'])
    evidence=dict(anchors=len(observed),uniqueLines=len({keys[j] for j in ordered}),
                  offset=round(delta,4),spread=round(mad,4))
    return dict(approved=False,reason='stage-passages',confidence=.68,lines=rows,words=words,evidence=evidence)


def refine_onsets(report,scores,name,duration):
    # Run alignment only *after* rejecting unproved text. Forced alignment
    # alone can put a plausible timestamp on the wrong word. Never use that
    # timestamp to raise the confidence or to admit a new line.
    words=report['words']
    events=[_Event(w['word'],w['start'],w['end']) for w in words]
    observations=sung_words.align(events,scores,name)
    revised,selected=sung_words.correct(events,observations,duration,name,
        tune=dict(limit=.32,weight=.55,group=.31,minimum=.34,first=.22))
    for row in report['lines']:
        k=row['firstWord']
        row['start']=revised[k].s
        row['end']=revised[k+row['wordCount']-1].e
    for old,new in zip(words,revised):
        if abs(new.s-old['start'])>.177:raise ValueError('Word crossed clock limit')
        old['start'],old['end']=new.s,new.e
    report['evidence']['measuredWords']=len(selected)


def prepare(path,imported,model):
    root=timing.ROOT
    key=timing.digest(path)
    if (path.with_suffix('.lrc').exists() or recovery.qa.canonical(path) in imported or
            not (root/'synced-lyrics'/(key+'.json')).is_file()):return
    prior=root/'refined-lyrics'/(key+'.json')
    if not prior.exists() or timing.read_json(prior).get('approved') is not False:return
    candidate,stamp,files=timing.file_inputs(root,path)
    if candidate['confidence']<.95 or abs(candidate.get('resultDuration',0)-candidate['duration'])>1.5:return
    sources,activity=timing.load_sources(path,files,stamp,imported)
    if sources.get('VDJ') or not activity.x:return
    name=recovery.frame_model(path,stamp,candidate,all_languages=True)
    try:
        scores=model.read(path,name)
    except FileNotFoundError:
        # The original pass may have chosen the model from a different set
        # of track tags. Use only a verified cache for this exact stem.
        name='english' if name=='multilingual' else 'multilingual'
        scores=model.read(path,name)
    symbols=indic.MMS_LABELS if name=='multilingual' else indic.ENGLISH_LABELS
    heard=indic.bursts(scores,6,alphabet=symbols)
    lines,ref=timing.reference(candidate['lines'],candidate.get('words'))
    report=passages(lines,ref,heard,sources,activity,stamp['duration'])
    if report:
        refine_onsets(report,scores,name,stamp['duration'])
        if timing.file_inputs(root,path)[1]!=stamp:raise ValueError('Recording changed')
        return dict(stamp,**report,stemAudioModified=timing.mtime(root/'stems-audio'/(path.name+'.wav')))


def main():
    args=argparse.ArgumentParser(description=__doc__)
    args.add_argument('--apply',action='store_true',help='Publish only to the private projector cache')
    args.add_argument('--files',nargs='+',type=Path,help='Selected recordings from the Mac library')
    args.add_argument('ids',type=int,nargs='*')
    options=args.parse_args()
    if options.files and options.ids:args.error('Choose files or library IDs')
    os.umask(0o077)
    root=timing.ROOT
    model=recovery.VocalFrames('cpu',False)
    imported={recovery.qa.canonical(k):v for k,v in recovery.fetch.as_dict(root/'speech/virtualdj.json').items()}
    totals=Counter()
    if options.files:
        # A new audio import may not have a film manifest yet.
        selected=list(dict.fromkeys(path.resolve() for path in options.files))
        jobs=[dict(id=i+1,file=path,sha=timing.digest(path)) for i,path in enumerate(selected)]
    else:
        jobs=[record for record in timing.read_json(root/'films/tracks.json')
              if not options.ids or record['id'] in options.ids]
    for i,record in enumerate(jobs,1):
        sung_words.ready()
        if options.files:print(i,'/',len(jobs),'checking projector passages',flush=True)
        path=Path(record['file'])
        if timing.digest(path)!=record['sha']:raise ValueError('Mismatched library entry')
        try:
            result=prepare(path,imported,model)
        except (OSError,ValueError,KeyError,TypeError) as e:
            totals['unavailable']+=1
            print(record['id'],type(e).__name__)
            continue
        if not result:continue
        target=root/'stage-passages'/(result['key']+'.json')
        if options.apply and (not target.exists() or timing.read_json(target)!=result):
            target.parent.mkdir(exist_ok=True)
            timing.atomic_json(target,result)
        totals['songs']+=1
        totals['lines']+=len(result['lines'])
        totals['words']+=len(result['words'])
        totals['measuredWords']+=result['evidence']['measuredWords']
        print(record['id'],len(result['lines']),'lines',len(result['words']),'words',result['evidence'])
    print('Published' if options.apply else 'Preview only',dict(totals))


if __name__=='__main__':main()
