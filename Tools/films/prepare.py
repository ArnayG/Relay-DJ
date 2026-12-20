"""Prepare video-only projector sidecars and atomically publish their index.

This script runs offline. Exposures are sampled by Apple Vision. One compact
little-endian file per cut holds frame times, two focus pulls, movement,
lighting and edit boundaries. The live player never analyzes faces or sound.
"""
import argparse
import array
import json
import math
import os
from pathlib import Path
from statistics import median, pstdev
import re
import subprocess
import sys
import time

from focus import cuts_for, shot
from search import directory as root, home, pause_for_playback, queue, save

VERSION = 2
TUNAK = "tunak"


def smooth(rows, rate):
    # Two-sided exponential smoother, confined to a shot. Fast action gets
    # a short trail, but the focus cannot bleed across a hard cut.
    a = 1 - math.exp(-1 / (rate * .095))
    def forward(sequence):
        last = None
        for row in sequence:
            last = row if last is None else [p + a*(q-p) for p,q in zip(last,row)]
            yield last
    return list(forward(list(forward(rows))[::-1]))[::-1]


def encode(raw, meta):
    frames, lights = raw["frames"], raw["lights"]
    fps = meta['fps']
    aspect = meta['width']/meta['height']
    if not (len(lights) == len(frames) and len(frames)>80 and
            all(i == frame[0][0] for i,frame in enumerate(frames)) and
            all(a[0] < b[0] for a,b in zip(lights,lights[1:])) and
            abs(lights[-1][0] - meta["length"]) < .55):
        raise ValueError("Unexpected video timestamps")
    cuts = cuts_for(frames)
    visible = [row for row in lights if row[-2]<.28 and row[-1]>.72]
    crop = 0.
    if len(visible) > len(frames)*.7:
        # Preserve widescreen titles on cuts with a hard matte.
        bar = sorted(min(l[-2],1-l[-1]) for l in visible)
        crop = max(0.,min(.17,bar[len(bar)//8] - .012))
    # Some 4:3 concert transfers put moving graphics in the letterbox.
    # A measured aperture from the reviewed cut also applies to its lamps.
    if 'matteInset' in meta:
        crop=float(meta['matteInset'])
        if not 0<=crop<=.17:raise ValueError("Invalid film aperture")
    moving = sum(f[0][1] >= 3 for f in frames)/len(frames)
    # A black-and-white tracking shot can be highly dynamic with zero
    # hard cuts. Require distributed activity in small windows so a single
    # moving title or fade at the beginning never qualifies a still cover.
    window=max(1,round(fps*3))
    windows=[frames[i:i+window] for i in range(0,len(frames),window)]
    active=sum(sum(f[0][1]>=2 for f in w)>=.075*len(w) for w in windows)/len(windows)
    focus = 0
    records = array.array('f')
    for start,stop in zip(cuts,cuts[1:]):
        motion = smooth([lights[i][1:6]+[min(1.,frames[i][0][1]/32) if i>start else 0.]
                         for i in range(start,stop)],fps)
        for i, (faces, light) in enumerate(zip(shot(frames,start,stop,aspect,fps), motion), start):
            if faces[3] > .25: focus += 1
            x,y,r,g,b,energy = light
            # Five float4 vectors. Keep a cut identifier and its end as
            # well as the PTS for variable-rate material and seeking.
            records.extend(faces + [x,y,energy,lights[i][0]-lights[start][0],
                           r,g,b,crop, lights[i][0],lights[start][0],lights[stop-1][0],float(start)])
    if (len(records) != len(frames)*20 or
            not all(math.isfinite(v) for v in records) or records.itemsize != 4):
        raise ValueError("Invalid focus file")
    if sys.byteorder == 'big': records.byteswap()
    continuous=(active>=.48 and moving>=.10 or active>=.37 and moving>=.045 and focus>.13*len(frames) or
                active>=.33 and moving>=.12 and max(f[0][1] for f in frames)>=12)
    # Some official visualizers move only a small illuminated part of the
    # frame. Require sustained motion *and* changing light throughout the
    # shot. Changing the tint of a static album cover is insufficient.
    animated_light=(active>=.40 and moving>=.08 and len(windows)>=6 and
                    sum(pstdev(row[i] for row in lights)>.13 for i in (3,4,5))>=2)
    varied=moving>=.12 and len(cuts)>=4
    return records.tobytes(), dict(continuous=continuous,activeWindows=round(active,4),frameCount=len(frames), shots=len(cuts)-1, focused=focus,
             moving=round(moving,4), crop=round(crop,4), cameraVersion=VERSION,
             cameraIssue='' if varied or continuous or animated_light else 'Check for still artwork')


def publisher_lyrics(name,meta):
    from provenance import category
    record=meta.get('id')
    if not isinstance(record,int) or not re.fullmatch(r'[A-Za-z0-9_-]{11}',name):return False
    search=root/'search'/f'{record}.json'
    if not search.is_file():return False
    return any(item.get('id')==name and item.get('channel_is_verified') is True and
               category(name,item.get('title') or '')=='Lyric video' for item in json.loads(search.read_text()))


def moving_letters(raw):
    """Fraction of six-second windows with changing bright strokes at 2 fps.

    Only used for verified lyric editions. A locked camera or very thin type
    can fail the normal full-frame motion test. Require local high contrast
    across two frames, excluding static letters and global brightness ramps.
    """
    width,height=176,92
    stride=width*height
    if len(raw)%stride or len(raw)<stride*96:return 0.
    light=bytes(int(i>=139) for i in range(256))
    dark=bytes(int(i<=99) for i in range(256))
    previous=None
    active=[]
    for n in range(0,len(raw),stride):
        pixels=raw[n:n+stride]
        hi=int.from_bytes(pixels.translate(light),'little')
        lo=int.from_bytes(pixels.translate(dark),'little')
        # A light stroke has a darker neighbour, either horizontal or vertical.
        edge=hi & ((lo<<8)|(lo>>8)|(lo<<(8*width))|(lo>>(8*width)))
        if previous is not None:
            last_edge,last_dark=previous
            changed=(edge & last_dark)|(last_edge & lo)
            active.append(changed.to_bytes(stride,'little').count(1)>=stride*.0025)
        previous=edge,lo
    windows=[any(active[k:k+12]) for k in range(0,len(active)-5,12)]
    return sum(windows)/len(windows)


def inspect_letters(video,meta):
    if not 48<=meta['length']<=850:return 0.
    raw=subprocess.check_output(['ffmpeg','-nostdin','-v','error','-threads','1','-i',video,
        '-an','-filter_threads','1','-vf','fps=2,scale=192:108:flags=area,format=gray,crop=176:92',
        '-frames:v','1702','-f','rawvideo','-'],timeout=150)
    return moving_letters(raw)


def generate(name, video, meta, force=False):
    points = root / f'frames/{name}.json'
    binary = root / f'camera/{name}.bin'
    stats = root / f'camera/{name}.json'
    signature = dict(videoBytes=meta['videoBytes'], videoTime=meta['videoTime'], cameraVersion=VERSION)
    if 'matteInset' in meta:signature['matteInset']=meta['matteInset']
    if not force and stats.exists() and binary.exists():
        index = json.loads(stats.read_text())
        if ((not index.get('cameraIssue') or index.get('motionCheck')==3 or
             (index.get('motionCheck')==2 and not publisher_lyrics(name,meta))) and
                index.get('matteInset')==meta.get('matteInset') and all(index.get(k)==v for k,v in signature.items())
                and binary.stat().st_size==index['frameCount']*80):
            return index
    pause_for_playback()
    if not points.exists() or points.stat().st_mtime < video.stat().st_mtime:
        subprocess.run([root/'exposures',video,points,home/'.build/on-air'],check=True)
    data, index = encode(json.loads(points.read_text()),meta)
    index.update(signature)
    index['framedAt']=time.time()
    if index['cameraIssue'] and publisher_lyrics(name,meta):
        activity=inspect_letters(video,meta)
        index['letterWindows']=round(activity,4)
        if activity>=.60:index['cameraIssue']=''
    index['motionCheck']=3
    tmp = binary.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_bytes(data)
    tmp.replace(binary)
    save(stats,index)
    print(name, index['shots'],'shots,',index['focused'],'frames in focus',
          index['cameraIssue'] or 'prepared', flush=True)
    return index


def entries():
    plan = json.loads((root/'plan.json').read_text())
    for row in json.loads(queue.read_text()):
        key, n = row['token'], str(row['id'])
        ident = plan.get(n)
        if not ident or not re.fullmatch(r'[A-Za-z0-9_-]{11}',ident): continue
        match = root/f'align/{key}.json'
        video = root/f'inbox/{ident}.mp4'
        if not video.is_file() or not match.exists(): continue
        meta = json.loads(match.read_text())
        if (meta.get('issue') or not meta.get('spans') or meta['videoID']!=ident
                or meta['fileKey']!=row['sha'] or meta['key']!=key): continue
        try:
            song = Path(row['file']).stat()
            source = video.stat()
        except OSError:
            continue
        if (meta['audioBytes']!=song.st_size or meta['videoBytes']!=source.st_size or
            meta['audioTime']!=song.st_mtime or meta['videoTime']!=source.st_mtime):
            continue
        yield row, video, meta


def describe(row,meta,info,cache=root):
    from provenance import category
    video=meta['videoID']
    source=cache/f"search/{row['id']}.json"
    title=''
    if source.is_file() and not video.startswith('LCL_'):
        title=next((r.get('title') or '' for r in json.loads(source.read_text()) if r.get('id')==video),'')
    # The local steady print retains the publisher's animated type. Prevent a
    # second layer of handwritten words, just like the original lyric edition.
    printed=(video.startswith('LCL_') and meta.get('typePrint') in ('foil','phosphor')
             and re.fullmatch(r'[A-Za-z0-9_-]{11}',meta.get('printSource','')))
    panorama=video.startswith('LCL_') and meta.get('panoramaSource')=='Nk8C9FdCdJQ'
    kind='360° visualizer' if panorama else 'Lyric video' if printed else category(video,title)
    return dict(meta,sourceKind=kind,
                **{k:info[k] for k in ('cameraVersion','frameCount','shots','focused','moving')})


def publish():
    from provenance import verified
    good = []
    for row, video, meta in entries():
        if not verified(root,meta):continue
        name=meta['videoID']
        stats=root/f'camera/{name}.json'
        binary=root/f'camera/{name}.bin'
        if not stats.is_file() or not binary.is_file():continue
        info=json.loads(stats.read_text())
        if (info['cameraVersion']!=VERSION or info['cameraIssue'] or
            info['videoBytes']!=meta['videoBytes'] or info['videoTime']!=meta['videoTime']
            or info['frameCount']*80!=binary.stat().st_size):continue
        # A record identity alone cannot select a cut (club edits often
        # have exactly the same artist and title as the album).
        from sequence import forward, screen
        if 'interludes' not in meta or screen(meta)!=forward(meta['spans']):
            from program import program
            program(row,meta)
            save(root/f"align/{row['token']}.json",meta)
        good.append(describe(row,meta,info))
    save(root/'catalog.json',good)
    return len(good)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('ids',nargs='*',type=int)
    p.add_argument('--tunak',action='store_true')
    p.add_argument('--authored',action='store_true',help='Measure lighting for the three hand-edited films')
    p.add_argument('--force',action='store_true')
    p.add_argument('--publish',action='store_true')
    p.add_argument('--follow',type=int,default=0)
    args=p.parse_args()
    os.umask(0o077)
    for folder in ('frames','camera'): (root/folder).mkdir(parents=True,exist_ok=True)
    if args.tunak or args.authored:
        sources=[(TUNAK,12666936,480,360,25.,6409)]
        if args.authored:
            sources.extend([('dakiti-cut',27036965,1280,720,24000/1001,5129),
                            ('balam',59369598,1280,720,25.,6490)])
        for name,size,w,h,fps,frames in sources:
            src=home/'.build'/name/'Original.mp4'
            if not src.exists() and args.authored:
                print(name,'source absent')
                continue
            stamp=src.stat()
            if stamp.st_size!=size:raise ValueError(f"Unexpected {name} edition")
            pause_for_playback()
            info=generate(name,src,dict(width=w,height=h,fps=fps,length=frames/fps,
                          videoBytes=size,videoTime=stamp.st_mtime),args.force)
            if info['frameCount']!=frames:raise ValueError(f"Unexpected {name} frame count")
        if not args.ids and not args.follow:return
    if args.publish:
        print(publish(),'ready')
        return
    seen=set()
    last=time.monotonic()
    while True:
        for row,video,meta in entries():
            name=meta['videoID']
            if (args.ids and row['id'] not in args.ids) or name in seen: continue
            seen.add(name)
            try:
                generate(name,video,meta,args.force)
                print(row['id'],publish(),'indexed',flush=True)
            except Exception as e:
                print('error',name,type(e).__name__,str(e)[:180],flush=True)
            last=time.monotonic()
        if time.monotonic()-last>=args.follow:break
        time.sleep(6)
    print(publish(),'ready')


if __name__=='__main__':main()
