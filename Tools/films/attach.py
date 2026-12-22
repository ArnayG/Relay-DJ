"""Match a local music video to one recording without changing live playback.

No network access. A failed candidate never replaces an active edit. The player
reads only catalog.json, which is published last in one atomic rename.
"""
import argparse
import base64
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

from align import analyze, confirm, fingerprint, pcm
from inventory import merge
from panels import for_import
from prepare import describe, generate
from program import program
from provenance import signature
from search import directory as root, home, pause_for_playback, save


class Rejected(Exception):
    pass


def read(path,default):
    return json.loads(path.read_text()) if path.is_file() else default


def recording(cache,key,fresh=None):
    rows=read(cache/'tracks.json',[])
    current=next((r for r in rows if r['sha']==key),None)
    if not re.fullmatch('[0-9a-f]{64}',key):
        raise Rejected('Select one local recording')
    if fresh:
        digest=lambda text:hashlib.sha256(text.encode()).hexdigest()
        if (key!=fresh['sha'] or key!=digest(fresh['file']) or fresh['token']!=digest(fresh['record'])[:24]
            or not Path(fresh['file']).is_file() or not 24<fresh['duration']<=900):
            raise Rejected('The selected track has changed')
        if current and current['token']!=fresh['token']:
            raise Rejected('Refresh the music library first')
        if any(r['sha']!=key and r['token']==fresh['token'] for r in rows):
            raise Rejected('Resolve duplicate editions of this recording first')
        reserved=[int(p.stem) for p in (cache/'search').glob('*.json') if p.stem.isdigit()]
        current=merge([fresh],rows,reserved)[0]
    if not current:
        raise Rejected('Refresh the local film inventory')
    if current.get('custom') or any(c['fileKey']==key for c in read(cache/'catalog.json',[])):
        raise Rejected('This recording already has a film')
    return current


def normalized(source,destination,item):
    # Only decode a user-chosen, self-contained local container. Do not
    # resolve manifests, follow external data references, or read URLs.
    if not source.is_file() or source.suffix.lower() not in ('.mov','.mp4','.m4v','.mkv','.webm'):
        raise Rejected('Choose an unprotected MP4, MOV, M4V, MKV or WebM file')
    limits=['-protocol_whitelist','file,pipe','-format_whitelist','mov,matroska,webm']
    result=json.loads(subprocess.check_output(['ffprobe','-v','error',*limits,'-show_entries',
        'stream=codec_type,width,height:format=duration','-of','json',str(source)],timeout=15))
    tracks=result.get('streams',[])
    v=next((s for s in tracks if s['codec_type']=='video'),None)
    length=float(result.get('format',{}).get('duration',0))
    if not v or not (65<=length<=850 and 160<=v['width']<=8192 and 144<=v['height']<=8192):
        raise Rejected('Choose a complete 65 to 850 second music video')
    if not any(s['codec_type']=='audio' for s in tracks):
        raise Rejected('This video needs its original soundtrack for timing')
    if shutil.disk_usage(destination.parent).free<3*1024**3:
        raise Rejected('Free 3 GB for video preparation')
    pause_for_playback()
    # Fail quickly on unrelated audio, before spending time encoding video.
    # Check the finished copy again since a remux can shift the time origin.
    print('Checking original soundtrack',flush=True)
    match,_,witnesses=confirm(pcm(item['file']),pcm(source,limits),item['duration'])
    if match[3] or not witnesses or not witnesses['passed']:
        raise Rejected('Different soundtrack or insufficient timing evidence')
    pause_for_playback()
    print('Making a projector copy',flush=True)
    subprocess.run(['ffmpeg','-nostdin','-v','error','-threads','2','-filter_threads','1',
        *limits,'-i',str(source),'-map','0:v:0','-map','0:a:0','-map_metadata','-1',
        '-map_chapters','-1','-t','850','-vf',
        "scale=w='min(1280,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1,fps=30",
        '-pix_fmt','yuv420p','-c:v','libx264','-preset','veryfast','-threads','2','-crf','18','-g','30',
        '-maxrate','8M','-bufsize','12M','-c:a','aac','-b:a','192k','-movflags','+faststart',
        str(destination)],timeout=900,check=True)


def digest(path):
    d=hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda:f.read(1<<20),b''):
            d.update(block)
    return d.digest()


def safe_edit(cut,check):
    if (cut.get('issue') or not check or not check.get('passed') or
        not .6<=cut['coverage']<=1.001 or not cut['quality']>.2 or
        not 65<=cut['length']<=850 or not 0<len(cut['spans'])<320):
        raise Rejected('Different soundtrack or insufficient timing evidence')
    cursor=covered=0.
    for lo,hi,rate,delta in cut['spans']:
        if not (cursor<=lo<hi<=cut['duration']+.01 and .89<=rate<=1.11 and
                -.02<=lo*rate+delta<hi*rate+delta<=cut['length']+.3):
            raise Rejected('Video timing does not fit this recording')
        cursor=hi
        covered+=hi-lo
    if not math.isclose(covered/cut['duration'],cut['coverage'],abs_tol=.00099):
        raise Rejected('Timing map has gaps')


def install(cache,item,cut,check,info):
    """Use this only after a full picture, acoustic and provenance check."""
    safe_edit(cut,check)
    key=item['sha'];video=cut['videoID'];n=str(item['id'])
    if not re.fullmatch(r'[a-zA-Z0-9_-]{11}',video) or not re.fullmatch('[a-f0-9]{24}',item['token']):
        raise Rejected('Invalid source identity')
    path=cache/'inbox'/(video+'.mp4')
    camera=cache/'camera'/(video+'.bin')
    if (info['cameraIssue'] or info.get('cameraVersion')!=2 or not 80<=info['frameCount']<=54000 or
        info['videoBytes']!=cut['videoBytes'] or info['videoTime']!=cut['videoTime'] or
        camera.stat().st_size!=info['frameCount']*80):
        raise Rejected('Static artwork or incomplete video')
    if (key!=cut['fileKey'] or cut['key']!=item['token'] or cut['duration']!=item['duration'] or
        any(cut[k]!=v for k,v in fingerprint(item,video,path).items())):
        raise Rejected('One of the files changed during preparation')
    edits=read(cache/'catalog.json',[])
    if item.get('custom') or any(c['fileKey']==key or c['key']==item['token'] for c in edits):
        raise Rejected('A film is already installed for this recording')
    rows=read(cache/'tracks.json',[])
    if any((r['sha']==key)!=(r['id']==item['id']) for r in rows):
        raise Rejected('The track inventory changed')
    if not any(r['sha']==key for r in rows):rows.append(item)
    else:rows=[item if r['sha']==key else r for r in rows]
    entry=describe(item,cut,info,cache)
    changes={
        cache/'checks'/(key+'.json'):dict(check,videoID=video,fileKey=key,stamp=signature(cut)),
        cache/'align'/(item['token']+'.json'):cut,
        cache/'tracks.json':rows,
        cache/'override.json':{**read(cache/'override.json',{}),n:video},
        cache/'plan.json':{**read(cache/'plan.json',{}),n:video},
        cache/'catalog.json':edits+[entry],
    }
    before={p:read(p,None) for p in changes}
    wrote=[]
    try:
        for p,value in changes.items():
            save(p,value)
            wrote.append(p)
    except BaseException:
        for p in reversed(wrote):
            if before[p] is None:p.unlink(missing_ok=True)
            else:save(p,before[p])
        raise


def attach(item,src,inspect=False,gestures=False):
    print('Preparing video',flush=True)
    with tempfile.TemporaryDirectory(dir=root) as folder:
        staged=Path(folder)/'video.mp4'
        normalized(src,staged,item)
        stamp=digest(staged)
        video='LCL_'+base64.urlsafe_b64encode(stamp).decode()[:7]
        dest=root/'inbox'/(video+'.mp4')
        if dest.exists():
            if digest(dest)!=stamp:raise Rejected('Local video ID collision')
            staged=dest
        print('Checking soundtrack',flush=True)
        cut,check=analyze(item,video,staged)
        safe_edit(cut,check)
        if inspect:
            print('Audio match',round(cut['coverage']*100,1),'percent')
            return
        print('Measuring motion and focus',flush=True)
        info=generate(video,staged,cut,force=True)
        if info['cameraIssue']:raise Rejected('This looks like static artwork')
        program(item,cut)
        for_import(video,staged,info)
        pause_for_playback()
        # Keep source files immutable. Only move a normalized private copy.
        if staged!=dest:os.link(staged,dest)
        install(root,item,cut,check,info)
        # Gesture drawing is optional. Publish the verified film first,
        # then reuse the shared offline worker and its playback lock.
        if gestures and (root/'gesture-probe').is_file() and item.get('sourceKind')!='Lyric video':
            print('Measuring hand movements',flush=True)
            try:
                job=subprocess.run([sys.executable,'-B',str(home/'Tools/films/gestures.py'),video],
                                   cwd=home,capture_output=True)
                if job.returncode:
                    print('Film ready, hand drawing pending',flush=True)
            except OSError:
                print('Film ready, gesture worker unavailable',flush=True)
        print('Film ready',flush=True)


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source',type=Path)
    parser.add_argument('--key',required=True)
    parser.add_argument('--record',help='Current private track metadata from the Mac app')
    parser.add_argument('--inspect',action='store_true',help='Only compare soundtracks')
    parser.add_argument('--gestures',action='store_true',help='Also run the optional local body-motion analysis')
    parser.add_argument('--app',type=Path,help='Render one new rehearsal in the signed local Mac app')
    args=parser.parse_args()
    os.umask(0o077)
    for f in ('inbox','align','checks','camera','frames'):(root/f).mkdir(exist_ok=True,parents=True)
    marker=home/'.build/on-air'
    if marker.exists() and time.time()-marker.stat().st_mtime<6:
        raise Rejected('Pause both decks before preparing video')
    with (root/'attach.lock').open('a') as lock:
        try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:raise Rejected('Another video is being prepared')
        item=recording(root,args.key,json.loads(args.record) if args.record else None)
        attach(item,args.source.resolve(strict=True),args.inspect,args.gestures)
        if args.inspect:return
        if args.app:
            pause_for_playback()
            print('Rendering preview',flush=True)
            run=subprocess.run([sys.executable,'-B',str(home/'Tools/films/samples.py'),'--app',str(args.app),
                                str(item['id'])],cwd=home,timeout=240)
            if run.returncode:print('Film ready, preview pending',flush=True)
        from report import main as report
        report()


if __name__=='__main__':
    try:main()
    except Rejected as problem:
        print('Skipped:',problem,flush=True)
        raise SystemExit(2)
    except (OSError,ValueError,KeyError,IndexError,subprocess.SubprocessError):
        print('Skipped: Could not prepare local video. Check the file and offline tools.',flush=True)
        raise SystemExit(1)
