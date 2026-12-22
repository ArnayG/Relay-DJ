"""Write a private, per-recording video coverage and recovery list."""
from collections import Counter
from datetime import datetime
import json
import os
import re
from provenance import category, signature
from sequence import screen,duration
from pathlib import Path
from panel_data import mapped
from gesture_paths import events, album_intervals, authored_spans
from search import directory as root, home, queue

# Keep these checks consistent with the three hand-authored native readers.
AUTHORED = {
    'badbunny|dakiti': ('dakiti-cut', 27_036_965),
    'dalermehndi|tunaktunaktun': ('tunak', 12_666_936),
    'vishaldadlani|balampichkari': ('balam', 59_369_598),
}


def read(name,default):
    p = root/name
    return json.loads(p.read_text()) if p.is_file() else default


def escape(label):
    return label.replace('|',r'\|').replace('\n',' ').strip()


def intact(row,cut):
    v=root/'inbox'/(cut['videoID']+'.mp4')
    camera=root/'camera'/(cut['videoID']+'.bin')
    return (0.60<=cut['coverage']<=1.001 and cut['quality']>.2 and
            cut['key']==row['token'] and abs(cut['duration']-row['duration'])<.12 and
            all(p.is_file() and p.stat().st_size==cut[k+'Bytes']
                and abs(p.stat().st_mtime-cut[k+'Time'])<.001
                for p,k in ((v,'video'),(Path(row['file']),'audio'))) and
            camera.is_file() and camera.stat().st_size==80*cut['frameCount'])


def movement(row,cut):
    if row['custom'] and row['record'] in AUTHORED:
        folder,_=AUTHORED[row['record']]
        key={'balam':'holi','dakiti-cut':'dakiti','tunak':'tunak'}[folder]
        groups,stamp=events(root/'gestures',key,home/'.build'/folder/'Original.mp4')
        return album_intervals(authored_spans(key,row['duration']),groups),stamp
    if not cut or cut.get('sourceKind')=='Lyric video':
        return [],None
    key=cut['videoID']
    groups,stamp=events(root/'gestures',key,root/'inbox'/(key+'.mp4'))
    return album_intervals(screen(cut),groups),stamp


def main():
    os.umask(0o077)
    rows=json.loads(queue.read_text())
    plan=read('plan.json',{})
    cuts={c['fileKey']:c for c in read('catalog.json',[])}
    tests={(t['fileKey'],t['videoID']):t for t in read('tested.json',[])}
    ready,missing,manual,films=[],[],[],[]
    reasons=Counter()
    gallery={i['fileKey']:i for i in read('gallery.json',[])}
    types=Counter()
    breaks=passed=frames=checks=links=shows=0
    motion=Counter()
    for r in sorted(rows,key=lambda x:x['title'].lower()):
        title=escape(r['title'])+' — '+escape(r['artist'])
        n=str(r['id'])
        target=plan.get(n,'')
        cut=cuts.get(r['sha'])
        clip=gallery.get(r['sha'])
        def watch(expected,label):
            if clip and clip['source']==expected and '/' not in clip['file'] and (home/'Previews/Video Samples'/clip['file']).is_file():
                return '['+label.replace('[','(').replace(']',')')+'](<Video Samples/'+clip['file']+'>)'
            return label
        if r['custom'] and r['record'] in AUTHORED:
            folder,size=AUTHORED[r['record']]
            video=home/'.build'/folder/'Original.mp4'
            if video.is_file() and video.stat().st_size==size:
                films.append(folder)
                manual.append(watch(folder,title))
                links+=int(manual[-1]!=title)
                gestures=len(movement(r,cut)[0])
                if gestures:
                    motion[r['sha']]=gestures
                    manual[-1]+=f" · {gestures} hand movements"
                types['Custom music video edit']+=1
                continue
        if cut and intact(r,cut):
            video=cut['videoID']
            films.append(video)
            test=tests.get((r['sha'],video))
            outcome='Awaiting check'
            if test and test.get('screening')==screen(cut):
                outcome='Review failed seek'
                if test['passed']:
                    passed+=1
                    frames+=test['tests']
                    outcome=f"{test['rendered']}/{test['tests']} passed"
            passages=sum(len(p)==3 and p[2]==0 for p in cut.get('interludes',[]))
            breaks+=bool(passages)
            source=next((i for i in read(f'search/{n}.json',[]) if i['id']==video),{})
            kind=cut.get('sourceKind') or category(video,source.get('title',''))
            types[kind]+=1
            src=(kind if video.startswith('LCL_') else f"[{kind}](https://www.youtube.com/watch?v={video})")
            verify=read('checks/'+r['sha']+'.json',{})
            timing='Pending'
            if verify.get('stamp')==signature(cut):
                if verify.get('passed'):
                    timing=f"{verify['p90MS']:.1f} ms"
                    checks+=1
                else:timing='Review'
            link=watch(video,title)
            links+=int(link!=title)
            gestures=len(movement(r,cut)[0])
            if gestures:
                motion[r['sha']]=gestures
            ordered=duration(screen(cut))/cut['duration']
            ready.append(f"| {link} | {src} | {cut['coverage']:.1%} | {ordered:.1%} | {timing} | {cut['shots']} | {gestures} | {passages} | {outcome} |")
            continue
        if not target:
            reason='No verified music video selected'
        elif not re.fullmatch('[a-zA-Z0-9_-]{11}',target):
            reason='Invalid video identifier'
        elif not (root/'inbox'/(target+'.mp4')).is_file():
            reason='Source unavailable' if (root/'logs'/(target+'.failed')).exists() else 'Waiting for video'
        else:
            a=read('align/'+r['token']+'.json',{})
            camera=read('camera/'+target+'.json',{})
            if a.get('videoID')!=target:
                reason='Awaiting audio match'
            else:
                reason=a.get('issue') or camera.get('cameraIssue') or 'Awaiting camera check'
        reasons[reason]+=1
        light=watch('LED',title)
        shows+=int(light!=title)
        missing.append('| '+light+' | '+escape(reason)+' | '+('LED' if light!=title else 'Pending')+' |')
    count=len(ready)+len(manual)
    lines=['# Relay video library','',datetime.now().astimezone().strftime('%d %b %Y · %H:%M %Z'),'',
        f"**{count} of {len(rows)} playable recordings** have footage. {len(missing)} use the live lighting or scene program.",
        f"{len(motion)} films have {sum(motion.values())} hand movements available in the album edit. "
        "Light breaks, reduced motion and other live choices may hide a movement.",
        f"Glass wall has colour maps for {mapped(root,films)} of {count} films. It follows the audio when no map is available.",
        f"{passed} of {len(ready)} matched editions passed {frames} native frame checks. "
        f"{breaks} include optional phrase-length LED breaks.",
        f"{checks} passed a separate soundtrack timing check. [Watch {links} video and {shows} light show previews](<Video Samples/Index.md>).",
        '', ' · '.join(label+' × '+str(n) for label,n in types.most_common()),'',
        '## Song-specific edits','']+['- '+label for label in manual]+[
        '', '## Still needed','',
        'A missing video never removes audio from the DJ library. A different edit may require its own match.',
        '']+[f'- {n} · {reason}' for reason,n in reasons.most_common()]+[
        '', '| Song | Reason | Preview |','| --- | --- | --- |']+missing+[
        '', '## Matched recordings','',
        'Matched time measures how much of the local audio matched the video soundtrack. '
        'In order counts the time that can play without repeating or reversing shots, before optional light breaks. '
        'P90 shows the absolute timing difference at the 90th percentile of independently matched audio windows. '
        'It excludes device latency and lyric timing. Click a song to watch its local sample when available. '
        'Checks verify the Mac renderer can seek to the requested frames. They do not assess artistic quality.',
        '', '| Song | Source | Matched time | In order | P90 | Shots | Movements | LED breaks | Frame checks |',
        '| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |']+ready+['']
    output=home/'Previews/Video Library.md'
    output.parent.mkdir(exist_ok=True)
    tmp=output.with_suffix('.tmp')
    tmp.write_text('\n'.join(lines))
    tmp.replace(output)
    print(f"{count}/{len(rows)} with video, {len(manual)} authored, {passed} seek-tested, {breaks} programmed")
    print(dict(reasons))

if __name__=='__main__':
    main()
