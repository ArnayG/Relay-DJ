"""Export private, short native rehearsal clips with the corresponding local audio."""
import argparse
import array
import bisect
import fcntl
import json
import math
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import uuid

from search import directory as root, home, queue, save, pause_for_playback
from report import AUTHORED, intact, read, escape, movement
from levels import soundtrack, scan, needs_trim, identify
from sequence import screen
from shot_data import current as shots_current

previews=home/'Previews/Video Samples'
renders=previews/'Render'
version=1
preview_version=3


def lyric_paths(row):
    base=home/'.build'
    filename=row['sha']+'.json'
    return [base/d/filename for d in ('refined-lyrics','stage-passages')]


def parse_clocks(output):
    clocks={}
    for key,value in re.findall(r'^Caption clock ([0-9a-f]{64}) ([0-9a-f]{64})$',output,re.M):
        if clocks.setdefault(key,value)!=value:
            raise ValueError('Two caption clocks reported for the same recording')
    if not clocks:raise ValueError('No rehearsal clocks. Check the local library and app version.')
    return clocks


def clocks_for(executable):
    # One muted scan, irrespective of the batch count. Captures manual offsets
    # as well as text revisions without invalidating the entire gallery when a
    # single record in a shared transcript or transliteration table changes.
    pause_for_playback()
    output=subprocess.check_output([str(executable),'--check','--film-stamps'],cwd=home,timeout=150,text=True)
    return parse_clocks(output)


def word_ranges(row):
    # These intervals only choose an audition point. Relay independently
    # checks the exact recording, vocal stem and source text before display.
    for file in lyric_paths(row):
        if not file.is_file():continue
        try:
            sheet=json.loads(file.read_bytes())
            if sheet['key']!=row['sha'] or not (sheet['approved'] or sheet.get('reason')=='stage-passages'):
                continue
            return [(v['start'],v['end']) for v in sheet['lines'] if 0<=v['start']<v['end']<=row['duration']]
        except (OSError,KeyError,ValueError,TypeError):
            continue
    return []


def phrase_score(start,length,windows):
    sung=sum(max(0,min(b,start+length)-max(a,start)) for a,b in windows)
    return min(1.,sung/(.65*length))


def score_window(cut, marks, raw, duration, length, beat, avoid=(), windows=(), gestures=()):
    """Prefer a well-lit motion phrase where picture and singer share a clock."""
    ts=raw[16::20]
    spans=screen(cut)
    def score(start):
        action=focus=matched=light=0.
        shots=set()
        still=longest=0
        for tick in range(4*length):
            t=start+tick/4
            span=next((s for s in spans if s[0]<=t<=s[1]),None)
            if span is None:continue
            when=span[2]*t+span[3]
            i=min(len(ts)-1,bisect.bisect_left(ts,when))*20
            matched+=1.
            action+=min(.75,raw[i+10])
            still=still+1 if raw[i+10]<.051 else 0
            longest=max(longest,still)
            focus+=max(raw[i+3],raw[i+7])
            light+=min(1.,sum(raw[i+12:i+15])*1.25)
            shots.add(raw[i+19])
        motion=min(1.,len(shots)/5.)
        value=(matched*3.0+action*.63+focus*.40+light*.48)/(length*4)
        breaks=sum(max(0,min(stop,start+length)-max(begin,start)) for begin,stop,_ in cut.get('interludes',[]))
        lyrics=.63*phrase_score(start,length,windows) if matched==4*length else 0.
        hand=sum(max(0,min(b,start+length-.32)-max(a,start+.24)) for a,b in gestures)
        art=.94*min(1,hand/1.65) if matched==4*length else 0.
        return value+.35*motion-.04*max(0,len(shots)-11)-.085*max(0,longest-5)-.09*breaks+lyrics+art
    scored=[]
    # Cover the whole recording when an analysis only has one or two
    # interesting arrival marks, keeping fallback windows on phrase boundaries.
    grid = max(2.,8*beat)
    base=marks[0]['at'] if marks else 0.
    options=list(marks or [])+[{'at':base+grid*j} for j in range(int((8-base)/grid),int((duration-length-base)/grid)+1)]
    for begin,end in gestures:
        at=(begin+end-length)*.5+4*beat
        options.append({'at':base+round((at-base)/(4*beat))*(4*beat)})
    for mark in options:
        start=mark['at']-4*beat
        if not (8<start<duration-length-6):continue
        if any(abs(start-old)<length*.8 for old in avoid):continue
        bonus=.29*float(mark.get('arrival',0))+.15*math.exp(-abs(start-duration*.3)/40)
        scored.append((score(start)+bonus,start))
    return round(max(scored,default=(0,min(20,duration-length)))[1],4)


# Local recording times. Keep the first excerpt recognizable and vary the
# section on retakes, avoiding the verses missing from the original singles.
AUTHORED_STARTS={
    'tunak':(41.9,82.8,25.8,136.4,260.3,221.5),
    'balam':(74.,99.,35.,183.,208.,250.),
    'dakiti-cut':(24.,60.,119.,74.,173.,10.),
}


def authored_start(folder,duration,length,avoid=()):
    starts=[s for s in AUTHORED_STARTS[folder] if s+length<=duration]
    if not starts:raise ValueError('Wrong length for authored video')
    for start in starts:
        if all(abs(start-old)>=length*.8 for old in avoid):return start
    # Every selected passage has been heard. Revisit the least recent one.
    return min(starts,key=lambda s:max((j for j,v in enumerate(avoid) if abs(s-v)<length*.8),default=-1))


def authored_signature(row,length):
    folder,size=AUTHORED[row['record']]
    file=home/'.build'/folder/'Original.mp4'
    if not file.is_file() or file.stat().st_size!=size:return
    return [version,folder,size,file.stat().st_mtime_ns,AUTHORED_STARTS[folder][0],length]


def clip(row,cut,length,avoid=(),gestures=()):
    if row['custom'] and row['record'] in AUTHORED:
        signature=authored_signature(row,length)
        if not signature:return
        at=authored_start(signature[1],row['duration'],length,avoid)
        if gestures and not avoid:
            at={'balam':81.25,'tunak':57.0,'dakiti-cut':13.0}[signature[1]]
    elif cut and intact(row,cut):
        cam=root/'camera'/(cut['videoID']+'.bin')
        a=array.array('f')
        a.frombytes(cam.read_bytes())
        if sys.byteorder=='big':a.byteswap()
        data=home/'.build/analysis-v1'/(row['sha']+'.plist')
        phrases=plistlib.loads(data.read_bytes())['phrases'] if data.is_file() else {}
        at=score_window(cut,phrases.get('marks'),a,row['duration'],length,phrases.get('beat',.5),avoid,word_ranges(row),gestures)
        signature=[version,cut['videoID'],cut['videoTime'],cut['audioTime'],cam.stat().st_mtime,length]
    else:return
    return dict(fileKey=row['sha'],start=at,frames=length*24,signature=signature,avoid=list(avoid))


def wall_signature(row,length,revision=3):
    st=Path(row['file']).stat()
    return [version,'LED',st.st_size,st.st_mtime,revision,length]


def playable_wall(source,current):
    # Keep the last rehearsal visible while the renderer upgrades the
    # lighting. Never reuse a clip from a different music file or length.
    return (len(source)==len(current)==6 and source[:4]==current[:4] and
            source[-1]==current[-1] and isinstance(source[4],int) and 1<=source[4]<=current[4])


def lights(row,length,avoid,revision=3):
    """Find a phrase around a measured arrival. Never count this as a film."""
    path=home/'.build/analysis-v1'/(row['sha']+'.plist')
    if row['duration']<length+.25 or not path.is_file():return
    cues=plistlib.loads(path.read_bytes()).get('phrases',{})
    beat=cues.get('beat') or .5
    marks=cues.get('marks',[])
    energy=cues.get('profile',[])
    candidates=[]
    windows=word_ranges(row)
    for m in marks:
        t=m['at']-min(length/3,beat*4)
        if t<3 or t+length>row['duration']-4 or any(abs(t-old)<length*.8 for old in avoid):continue
        center=round((t-cues.get('origin',0))/beat)
        phrase=energy[max(0,center):center+int(length/beat)]
        peak=sum(v.get('level',0)+v.get('attack',0) for v in phrase)/max(1,len(phrase))
        score=m.get('arrival',0)+.55*peak+.17*math.exp(-abs(t-row['duration']*.32)/36)
        candidates.append((score+1.35*phrase_score(t,length,windows),t))
    at=max(candidates,default=(0,min(row['duration']*.31,row['duration']-length-.1)))[1]
    return dict(fileKey=row['sha'],start=round(at,4),frames=length*24,wall=True,
                signature=wall_signature(row,length,revision),avoid=list(avoid))


def filename(row,record=None):
    name=re.sub(r'[\x00-\x1f/\\:|<>?*#"]',' ',row['title']+' — '+row['artist']).strip('. ')
    # The hash also distinguishes recordings truncated to the same display name.
    while len(name.encode())>196:name=name[:-1]
    revision=(record or {}).get('printID','')
    if revision and not re.fullmatch('[0-9a-f]{12}',revision):
        raise ValueError('Invalid preview revision')
    suffix='-'+revision if revision else ''
    return f"{name} · {row['sha'][:7]}{suffix}.mp4"


def combine(row,job,source,*,reprint=False):
    # A player, Finder or the Desktop sync provider can still hold the
    # previous edition. Publish a fresh name and switch the index only
    # after verifying the new copy. Shared links keep their original cut.
    revision=uuid.uuid4().hex[:12]
    output=previews/filename(row,{'printID':revision})
    if output.exists():raise ValueError('Preview name already in use')
    # Use the matching deck recording even when the source film has a soundtrack.
    job['levels']=soundtrack(source,output,job['frames']/24,row['file'],job['start'],job['frames'])
    job['audioPrint']=identify(output)
    job['printID']=revision
    if not reprint:
        job['renderedAt']=output.stat().st_mtime_ns
        source.unlink()


def balance(rows,done,ids):
    """Reprint only outlying auditions and preserve the order of the video edits."""
    pending=[]
    for row in rows:
        if ids and row['id'] not in ids:continue
        job=done.get(row['sha'])
        movie=previews/filename(row,job)
        if not job or not movie.is_file():continue
        if movie.is_symlink() or job.get('fileKey')!=row['sha']:
            raise ValueError('Unexpected preview destination')
        if not Path(row['file']).is_file():continue
        if not ids and job.get('audioPrint')==identify(movie):continue
        pending.append((row,job,movie))
    measurements=scan(movie for _,_,movie in pending)
    count=0
    for row,job,movie in pending:
        reading=measurements[movie]
        if not needs_trim(reading):continue
        pause_for_playback()
        if reading['sig']!=identify(movie):raise ValueError('Preview changed during level pass')
        job.setdefault('renderedAt',reading['sig'][1])
        combine(row,job,movie,reprint=True)
        save(root/'clips-ready.json',done)
        count+=1
        print(row['id'],'balanced',job['levels'],flush=True)
    print(count,'updated soundtracks',flush=True)


def index(rows,results):
    included=[]
    gallery=[]
    cuts={i['fileKey']:i for i in read('catalog.json',[])}
    for r in rows:
        record=results.get(r['sha'])
        if not record:continue
        name=filename(r,record)
        if not (previews/name).is_file():continue
        source=record.get('signature',[])
        c=cuts.get(r['sha'])
        if len(source)<4:continue
        is_wall=source[1]=='LED'
        if is_wall:
            if c or r['custom']:continue
            try:
                if not playable_wall(source,wall_signature(r,round(record['frames']/24))):continue
            except OSError:continue
        elif not r['custom'] and (not c or source[1:4]!=[c['videoID'],c['videoTime'],c['audioTime']]):continue
        kind='LED light show' if is_wall else (c or {}).get('sourceKind','Custom music video edit' if r['custom'] else 'Video')
        lettering=record.get('letteredFrames')
        gallery.append(dict(fileKey=r['sha'],title=r['title'],artist=r['artist'],file=name,kind=kind,
                            edition=record.get('renderedAt') or (previews/name).stat().st_mtime_ns,
                            letteredFrames=lettering,duration=r['duration'],
                            start=record['start'],length=record['frames']/24,source=source[1]))
        title=escape(r['title']+' — '+r['artist']).replace('[','(').replace(']',')')
        t=round(record['start'])
        words=' · timed lyrics' if lettering else ''
        included.append((title.lower(),f"- [{title}](<{name}>) · {t//60}:{t%60:02d} · {kind}{words}"))
    wall=sum(c['source']=='LED' for c in gallery)
    lines=['# Projector rehearsals','',
           f'{len(included)} local previews with sound. The times below are positions in your recording.',
           f'{len(included)-wall} use footage and {wall} use the LED program. Only reliable timed lyrics appear by default.','']
    if (previews.parent/'Mix Previews.md').is_file():
        lines.extend(['[Watch transitions and complete sets](<../Mix Previews.md>)',''])
    lines.extend(line for _,line in sorted(included))
    tmp=previews/'Index.tmp'
    tmp.write_text('\n'.join(lines)+'\n')
    tmp.replace(previews/'Index.md')
    save(root/'gallery.json',gallery)
    return gallery


def prepare_shots(executable,keys):
    # Keep a gallery clip playable if the DJ starts a deck between the
    # print and its contact sheet. The next pass resumes the missing stills.
    for k in range(0,len(keys),32):
        pause_for_playback()
        batch=keys[k:k+32]
        run=subprocess.run([str(executable),'--check','--film-shots','--shot-keys',','.join(batch)],
                           cwd=home,timeout=90+len(batch)*40)
        if run.returncode:raise SystemExit('Preview clips saved. Scene picker pending. Run the same command between sets.')


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('ids',type=int,nargs='*')
    p.add_argument('--app',required=True,type=Path)
    p.add_argument('--seconds',default=12,type=int,choices=range(6,25))
    p.add_argument('--batch',default=8,type=int,choices=range(1,17))
    p.add_argument('--refresh',action='store_true')
    p.add_argument('--with-wall',action='store_true',help='Include an explicitly labeled LED rehearsal where the song has no matched footage')
    p.add_argument('--alternate',action='store_true',help='Try a different musical phrase for specific queue IDs')
    p.add_argument('--index',action='store_true',help='Refresh the local gallery without rendering')
    p.add_argument('--plan',action='store_true',help='Show recording IDs and pending count without printing clips')
    p.add_argument('--balance',action='store_true',help='Measure existing samples and match their listening level without rendering video')
    p.add_argument('--limit',type=int)
    args=p.parse_args()
    if args.alternate and not args.ids:p.error('Select the recordings to reshoot')
    if args.plan and args.index:p.error('Choose a plan or an index refresh')
    if args.balance and (args.index or args.alternate or args.refresh or args.limit or args.plan):
        p.error('Use --balance by itself or with recording IDs')
    os.umask(0o077)
    renders.mkdir(parents=True,exist_ok=True)
    lock=(root/'clips.lock').open('a')
    fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
    executable=(args.app/'Contents/MacOS/Relay').resolve(strict=True)
    rows=json.loads(queue.read_text())
    cuts={i['fileKey']:i for i in read('catalog.json',[])}
    done=read('clips-ready.json',{})
    if args.balance:
        balance(rows,done,args.ids)
        index(rows,done)
        return
    build=int(plistlib.loads((args.app/'Contents/Info.plist').read_bytes())['CFBundleVersion'])
    wall_revision=3 if build>=37 else 2
    clocks={} if args.index or build<34 else clocks_for(executable)
    todo=[]
    for r in rows:
        if args.index:break
        if args.ids and r['id'] not in args.ids:continue
        current=done.get(r['sha'])
        if clocks and r['sha'] not in clocks:
            print(r['id'],'no local recording for preview',flush=True)
            continue
        stamp=[preview_version,clocks[r['sha']]] if clocks else ['legacy',build]
        gestures=[]
        if build>=39 and (r['custom'] or r['sha'] in cuts):
            gestures,signature=movement(r,cuts.get(r['sha']))
            stamp+=['brush-1',signature]
        if (current and current.get('previewStamp')==stamp and not args.refresh
                and not args.alternate and (previews/filename(r,current)).is_file()):
            previous=current.get('signature',[])
            c=cuts.get(r['sha'])
            if not c and not r['custom'] and len(previous)==6 and previous[1]=='LED' and previous==wall_signature(r,args.seconds,wall_revision):continue
            if r['custom'] and r['record'] in AUTHORED and previous==authored_signature(r,args.seconds):continue
            if (c and len(previous)==6 and previous[0]==version and previous[-1]==args.seconds and
                previous[1:4]==[c['videoID'],c['videoTime'],c['audioTime']] and
                previous[4]==(root/'camera'/(c['videoID']+'.bin')).stat().st_mtime and
                current.get('screenSpans')==c.get('screenSpans') and
                current.get('clockRevision')==c.get('clockRevision')):
                continue
        avoid=list(current.get('avoid',[])) if current else []
        if args.alternate and current:avoid.append(current['start'])
        job=clip(r,cuts.get(r['sha']),args.seconds,avoid,gestures)
        if not job and args.with_wall and not r['custom'] and not cuts.get(r['sha']):
            job=lights(r,args.seconds,avoid,wall_revision)
        if job:
            job['previewStamp']=stamp
            cut=cuts.get(r['sha'],{})
            for field in ('screenSpans','clockRevision'):
                if field in cut:job[field]=cut[field]
            todo.append((r,job))
        if args.limit and len(todo)>=args.limit:break
    todo.sort(key=lambda job:job[1].get('wall',False))
    if args.plan:
        print(len(todo),'clips pending',*(r['id'] for r,_ in todo))
        return
    gallery=index(rows,done)
    print('Preparing',len(todo),'short projector clips',flush=True)
    failures=[]
    for k in range(0,len(todo),args.batch):
        pause_for_playback()
        batch=todo[k:k+args.batch]
        save(root/'clips.json',[j for _,j in batch])
        began=__import__('time').time()
        result=subprocess.run([str(executable),'--check','--film-clips'],cwd=home,timeout=120+40*len(batch),
                              stdout=subprocess.PIPE,text=True)
        print(result.stdout,end='',flush=True)
        counts={key:int(frames) for key,frames in re.findall(r'^Clip ([0-9a-f]{64}) captions (\d+)$',result.stdout,re.M)}
        for row,job in batch:
            stage=renders/(row['sha']+'Stage.mp4')
            if not stage.exists() or stage.stat().st_mtime<began-.01 or (clocks and row['sha'] not in counts):
                failures.append(row['id']);continue
            try:
                pause_for_playback()
                combine(row,job,stage)
                job['letteredFrames']=counts.get(row['sha'])
                done[row['sha']]=job
                save(root/'clips-ready.json',done)
                print(row['id'],'ready at',job['start'],flush=True)
            except (ValueError,OSError,subprocess.SubprocessError) as error:
                print('Clip error',row['id'],type(error).__name__,flush=True)
                failures.append(row['id'])
        gallery=index(rows,done)
        if result.returncode and len(failures)>=len(batch):break
    if build>=38 and not args.index:
        selected={row['sha'] for row in rows if not args.ids or row['id'] in args.ids}
        if args.limit:selected={r['sha'] for r,_ in todo}
        pending=[c['fileKey'] for c in gallery if c['fileKey'] in selected and not shots_current(root,c)]
        prepare_shots(executable,pending)
    if failures:raise SystemExit('Clips needing review: '+str(failures))

if __name__=='__main__':main()
