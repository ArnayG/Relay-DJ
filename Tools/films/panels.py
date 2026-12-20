"""Measure the colour and light output for 16 × 8 fixtures, between sets."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
from tempfile import NamedTemporaryFile

import numpy as np

from panel_data import COLS, ROWS, FPS, HEADER, MAGIC, SIZE, valid
from report import AUTHORED, intact
from search import directory as root, home, pause_for_playback, queue


def develop(grid):
    # Average light in linear space. Soften cuts symmetrically to keep the
    # same clock after a seek. Estimate exposure over the whole recording.
    if grid.dtype != np.uint8 or grid.ndim != 4 or grid.shape[1:] != (ROWS,COLS,3) or len(grid)<3:
        raise ValueError('Unexpected fixture readings')
    rgb = np.square(grid.astype('f')/255.)
    padded = np.pad(rgb, ((2,2),(0,0),(0,0),(0,0)), mode='edge')
    rgb = sum(padded[k:k+len(rgb)] * w for k,w in enumerate([1,4,6,4,1])) / 16.
    # Preserve relative luminance within the shot. A cut to white should
    # move the colour, never fire every lamp at full power.
    level = np.mean(rgb, axis=(1,2,3),keepdims=True)
    shoulder = max(.045,float(np.quantile(level,.65)))
    gain = np.clip(.16/shoulder,.65,2.4)
    rgb *= gain / (.76+level*gain*1.8)
    return np.rint(np.sqrt(np.clip(rgb,0,1))*255).astype('uint8')


def prepare(source, meta, dest):
    frames=meta['frameCount']
    before=source.stat()
    if before.st_size!=meta['videoBytes'] or abs(before.st_mtime-meta['videoTime'])>.001:
        raise ValueError('Film changed')
    identity=before.st_size
    if valid(dest,frames,identity) and dest.stat().st_mtime>=max(before.st_mtime,meta.get('framedAt',0)):
        return False
    pause_for_playback()
    crop=min(.21,max(0.,meta.get('crop',0)))
    chain=(f'fps={FPS},crop=iw:trunc(ih*{1-2*crop}/2)*2,'
           f'scale={COLS}:{ROWS}:flags=area,format=rgb24')
    cmd=['ffmpeg','-v','error','-nostdin','-threads','1','-filter_threads','1','-i',source,
         '-an','-t','900','-vf',chain,'-f','rawvideo','-']
    raw=bytearray()
    with subprocess.Popen(cmd,stdout=subprocess.PIPE) as decoder:
        try:
            while True:
                piece=decoder.stdout.read(32768)
                if not piece:break
                raw+=piece
                pause_for_playback()
            if decoder.wait():raise ValueError('Lighting decode failed')
        finally:
            if decoder.poll() is None:decoder.terminate()
    rgb=develop(np.frombuffer(raw,'u1').reshape(-1,ROWS,COLS,3))
    after=source.stat()
    if (before.st_mtime_ns,before.st_size)!=(after.st_mtime_ns,after.st_size):
        raise ValueError('Source changed while metering')
    if not 1<len(rgb)<5401:raise ValueError('Invalid fixture duration')
    with NamedTemporaryFile(dir=dest.parent,delete=False) as f:
        f.write(HEADER.pack(MAGIC,frames,len(rgb),identity))
        f.write(rgb.tobytes())
        temp=Path(f.name)
    try:
        if not valid(temp,frames,identity):raise ValueError('Truncated lighting data')
        temp.replace(dest)
    finally:
        temp.unlink(missing_ok=True)
    return True


def for_import(name, source, meta):
    """Offer new cuts to the wall. Missing lights must never hide a valid film."""
    folder=root/'panels'
    try:
        folder.mkdir(mode=0o700,exist_ok=True)
        with (folder/'.lock').open('a') as lock:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            prepare(source,meta,folder/(name+'.bin'))
    except (OSError,ValueError,subprocess.SubprocessError) as exc:
        print('Glass will follow the music until the next lighting pass.',exc,flush=True)
        return False
    return True


def sources():
    catalog={c['fileKey']:c for c in json.loads((root/'catalog.json').read_text())}
    for r in json.loads(queue.read_text()):
        c=catalog.get(r['sha'])
        if r.get('custom') and r['record'] in AUTHORED:
            name=AUTHORED[r['record']][0]
            file=home/'.build'/name/'Original.mp4'
        elif c and intact(r,c) and re.fullmatch('[0-9a-zA-Z_-]{11}',c['videoID']):
            name=c['videoID']
            file=root/'inbox'/(name+'.mp4')
        else:continue
        meta=root/'camera'/(name+'.json')
        if file.is_file() and meta.is_file():
            yield r['id'],name,file,json.loads(meta.read_text())


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ids',type=int,nargs='*')
    parser.add_argument('--check',action='store_true')
    opt=parser.parse_args()
    os.umask(0o077)
    folder=root/'panels'
    folder.mkdir(mode=0o700,exist_ok=True)
    done=total=failures=0
    with (folder/'.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_SH if opt.check else fcntl.LOCK_EX|fcntl.LOCK_NB)
        for i,name,src,meta in sources():
            if opt.ids and i not in opt.ids:continue
            path=folder/(name+'.bin')
            total+=1
            try:
                if not opt.check and prepare(src,meta,path):
                    done+=1
                    if done%10==0 or opt.ids:print('Prepared',done,'last',i,flush=True)
                if (not valid(path,meta['frameCount'],src.stat().st_size)
                    or path.stat().st_mtime<max(src.stat().st_mtime,meta.get('framedAt',0))):
                    raise ValueError('Missing or stale fixture file')
            except (OSError,ValueError) as error:
                failures+=1
                print('Review',i,error,flush=True)
    print(total-failures,'of',total,'light maps ready,',done,'new')
    if failures or not total:raise SystemExit(1)


if __name__=='__main__':main()
