"""Make one private, deck-independent preview from a gallery recording."""
import argparse
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import time
import uuid

from levels import identify, soundtrack
from reels import register
from samples import renders
from search import directory as root, home, queue, save


MODES={'directed':'Film with light breaks','film':'Continuous film',
       'dual':'Film and separate wall','led':'LED wall'}
PROGRAMS=['Follow the music','LED matrix','Silver thread','Laser gantry','Eclipse','Light curtain','Glass wall']


class Unavailable(Exception):
    pass


def idle():
    marker=home/'.build/on-air'
    if marker.exists() and time.time()-marker.stat().st_mtime<6:
        raise Unavailable('Preview stopped for live playback')


def interval(duration,start,seconds):
    if (not math.isfinite(duration) or duration<2 or not math.isfinite(start) or start<0
            or seconds not in (0,20,45,90)):
        raise Unavailable('Check the preview time')
    if not seconds:start=0.
    frames=math.floor(min(duration-start,seconds or duration)*24)
    if not 48<=frames<=43200:
        raise Unavailable('Choose a start at least two seconds before the end or a shorter excerpt')
    return start,frames


def stage(app,job,mode,ink,output,program):
    idle()
    flags=[] if mode=='film' else ['--'+mode]
    if not ink:flags.append('--no-ink')
    command=[app/'Contents/MacOS/Relay','--check','--film-clips','--make-preview',
             '--wall-program',str(program),*flags]
    if output.is_symlink():raise Unavailable('Unexpected render destination')
    output.unlink(missing_ok=True)
    save(root/'clips.json',[job])
    completed=False
    with subprocess.Popen(command,cwd=home,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                          text=True,errors='replace') as renderer:
        try:
            for line in renderer.stdout:
                idle()
                match=re.fullmatch(r'Rendering (\d+) (\d+)\s*',line)
                if match:
                    print('Progress',min(92,int(92*int(match[1])/job['frames'])),flush=True)
                if line.startswith('Clip '+job['fileKey']+' captions '):
                    if not ink and line.split()[-1]!='0':
                        raise Unavailable('The selected app added lyrics. Use the latest Relay build')
                    completed=True
            if renderer.wait() or not completed or not output.is_file():
                raise Unavailable('Projection unavailable. Check the local film and motion preferences')
        finally:
            if renderer.poll() is None:renderer.terminate()


def make(args):
    if not re.fullmatch('[0-9a-f]{64}',args.key):raise Unavailable('Check recording identity')
    track=next((r for r in json.loads(queue.read_text()) if r['sha']==args.key),None)
    if not track or hashlib.sha256(track['file'].encode()).hexdigest()!=args.key:
        raise Unavailable('Recording changed. Refresh the library')
    clip=next((r for r in json.loads((root/'gallery.json').read_text()) if r['fileKey']==args.key),None)
    if not clip or (clip['source']=='LED' and args.mode!='led'):
        raise Unavailable('No matching film. Choose the LED wall')
    start,frames=interval(track['duration'],args.start,args.seconds)
    seconds=frames/24
    free=shutil.disk_usage(home).free
    if free<2*1024**3+seconds*(4_000_000 if args.mode=='dual' else 2_100_000):
        raise Unavailable('Free disk space or choose a shorter preview')
    song=Path(track['file'])
    stamp=identify(song)
    ready=root/'clips.json'
    old=json.loads(ready.read_text()) if ready.is_file() else None
    job=dict(fileKey=args.key,frames=frames,start=start,wall=args.mode=='led')
    renders.mkdir(exist_ok=True,parents=True)
    video=renders/(args.key+'-reelStage.mp4')
    result=home/'Previews'/('Reel-'+uuid.uuid4().hex+'.mp4')
    published=False
    try:
        print('Progress 0',flush=True)
        stage(args.app.resolve(),job,args.mode,not args.no_ink,video,args.wall_program)
        if identify(song)!=stamp:raise Unavailable('The recording changed during the preview')
        idle()
        print('Progress 94',flush=True)
        soundtrack(video,result,seconds,song,start,frames)
        idle()
        if identify(song)!=stamp:raise Unavailable('The recording changed during the preview')
        at='Full track' if not args.seconds else f'{int(start)//60}:{int(start)%60:02d} · {seconds:.0f}s'
        details=f"{track['artist']} · {MODES[args.mode]} · {at}"
        if args.mode!='film' and args.wall_program:details+=' · '+PROGRAMS[args.wall_program]
        if args.no_ink:details+=' · No added lyrics'
        # A late stop request must not split publication and its index update.
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        register([dict(file=result.name,title=track['title'],detail=details,
                       kind='Two screens' if args.mode=='dual' else 'Rehearsal')])
        published=True
        print('Ready',result.name,flush=True)
    finally:
        if old is None:ready.unlink(missing_ok=True)
        else:save(ready,old)
        video.unlink(missing_ok=True)
        if not published:result.unlink(missing_ok=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--app',type=Path,required=True)
    parser.add_argument('--key',required=True)
    parser.add_argument('--mode',choices=MODES,required=True)
    parser.add_argument('--wall-program',type=int,choices=range(len(PROGRAMS)),default=0)
    parser.add_argument('--no-ink',action='store_true')
    parser.add_argument('--start',type=float,default=0.)
    parser.add_argument('--seconds',type=int,choices=[0,20,45,90],default=20)
    args=parser.parse_args()
    os.umask(0o077)

    def cancel(*_):
        signal.signal(signal.SIGTERM,signal.SIG_IGN)
        raise Unavailable('Preview cancelled')

    signal.signal(signal.SIGTERM,cancel)
    with (root/'clips.lock').open('a') as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:raise Unavailable('Another preview is being prepared')
        make(args)


if __name__=='__main__':
    try:main()
    except Unavailable as err:
        print('Stopped',err,flush=True)
        raise SystemExit(1)
    except (OSError,ValueError,subprocess.SubprocessError):
        print('Stopped Could not finish the local preview. Check the media and export tools.',flush=True)
        raise SystemExit(1)
