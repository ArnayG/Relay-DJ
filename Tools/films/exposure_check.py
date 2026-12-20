"""Check every rendered frame for sustained clipping, blackouts or a stuck image.

Use this for native preview regression checks. It does not judge creative intent.
Cuts and overexposed shots in the underlying footage still need a human review.
"""
import argparse
from collections import deque
import json
import os
from pathlib import Path
import subprocess

from search import directory as root, home, pause_for_playback, save

VERSION=3
WIDTH=32
HEIGHT=18
DETAIL=256*144


def measure(frames):
    high=low=still=0
    peak=bottom=freeze=0
    means=[]
    trail=deque(maxlen=6)
    last=None
    for frame in frames:
        if not frame or len(frame)!=WIDTH*HEIGHT:
            raise ValueError("Incomplete frame")
        mean=sum(frame)/len(frame)
        means.append(mean)
        high=high+1 if mean>=232 else 0
        low=low+1 if mean<5 and sum(v>=35 for v in frame)<6 else 0
        if last is not None:
            difference=sum(abs(a-b) for a,b in zip(frame,last))/len(frame)
            # A thin moving laser can leave the panel average almost unchanged.
            # Look for spatially distributed changes over a quarter second.
            moving=difference>=.56 or (len(trail)==trail.maxlen and
                sum(abs(a-b)>=7 for a,b in zip(frame,trail[0]))>=8)
            still=0 if moving else still+1
        trail.append(frame)
        last=frame
        peak=max(peak,high)
        bottom=max(bottom,low)
        freeze=max(freeze,still)
    if not means:raise ValueError("No frames")
    return dict(frames=len(means),white=peak,black=bottom,still=freeze,
                avg=round(sum(means)/len(means),1),maximum=round(max(means),1),
                passed=bool(peak<9 and bottom<24 and freeze<48))


def check_detail(result,frames):
    """Verify fine beams that vanish in an area-averaged thumbnail at 24 fps."""
    if result['still']<48 or result['white']>=9 or result['black']>=24:
        return result
    last=None
    hold=worst=total=0
    for frame in frames:
        if len(frame)!=DETAIL:raise ValueError("Incomplete detail frame")
        total+=1
        if last is not None:
            # Require changes across the image, well above compression noise.
            moving=sum(abs(a-b)>=10 for a,b in zip(frame,last))>=DETAIL*.025
            hold=0 if moving else hold+1
            worst=max(worst,hold)
        last=frame
    # Require the whole clip at 4 Hz and err towards rejecting short holds.
    verified=total>=result['frames']//6 and worst<7
    return dict(result,detailStillSeconds=worst/4,detailVerified=verified,passed=verified)


def decode(path,filters,nbytes,check):
    cmd=['ffmpeg','-nostdin','-loglevel','error','-threads','1','-i',str(path),'-an','-sn',
         '-filter_threads','1','-vf',filters+',format=gray','-f','rawvideo','-pix_fmt','gray','-']
    with subprocess.Popen(cmd,stdout=subprocess.PIPE) as ff:
        result=check(iter(lambda:ff.stdout.read(nbytes),b''))
    if ff.returncode:raise ValueError("Decode failed")
    return result


def inspect(path):
    result=decode(path,f'scale={WIDTH}:{HEIGHT}:flags=area',WIDTH*HEIGHT,measure)
    if result['still']>=48 and result['white']<9 and result['black']<24:
        return decode(path,'fps=4,scale=256:144:flags=area',DETAIL,
                      lambda frames:check_detail(result,frames))
    return result


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('files',nargs='*',type=Path)
    p.add_argument('--gallery',action='store_true')
    args=p.parse_args()
    os.umask(0o077)
    path=root/'checks'/'printed.json'
    data=json.loads(path.read_text()) if path.is_file() else {}
    paths=[f.resolve() for f in args.files]
    if args.gallery:
        paths += [home/'Previews/Video Samples'/c['file']
                  for c in json.loads((root/'gallery.json').read_text())]
    if not paths:raise SystemExit('Supply --gallery or clip paths')
    failed=count=0
    for file in paths:
        key=file.name
        stat=file.stat()
        stamp=[VERSION,stat.st_size,stat.st_mtime_ns]
        if data.get(key,{}).get('stamp')!=stamp:
            pause_for_playback()
            result=inspect(file)
            data[key]=dict(stamp=stamp,**result)
            path.parent.mkdir(parents=True,exist_ok=True)
            save(path,data)
        result=data[key]
        if not result['passed']:failed+=1
        if not result['passed'] or file in args.files or not args.gallery:
            print(key, {k:v for k,v in result.items() if k!='stamp'},flush=True)
        count+=result['frames']
    print(len(paths)-failed,'of',len(paths),'exposure checks passed across',count,'frames')
    if failed:raise SystemExit(1)

if __name__=='__main__':main()
