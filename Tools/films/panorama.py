"""Reframe a verified local EAC video along an authored, album-timed camera path."""
import argparse
import base64
import bisect
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

from align import analyze, probe
from attach import digest, install, safe_edit
from panels import for_import
from prepare import generate
from program import program
from search import directory as root, home, pause_for_playback, queue, save
from typeprint import measure

FPS=24
SOURCE='Nk8C9FdCdJQ'
# Seconds in the Efecto 360 master, then camera yaw, elevation, horizontal
# angle of view. Each group is one take. The last angle is reached on the
# next cut. Positive longitude travels right through the back of the sphere.
# The middle chair empties at 1:03. Follow the walk behind the other chairs
# in a single, wider take and hold long enough to catch the return at 1:16.
TAKES=(
    ((0.,22,5,97),(9.8,50,2,88)),
    ((9.8,148,-4,113),(19.59,164,-3,100)),
    ((19.59,190,0,79),(29.39,173,-6,85)),
    ((29.39,128,-1,76),(38.48,140,-3,82)),
    ((38.48,165,-3,108),(48.99,175,-4,98)),
    ((48.99,107,-7,82),(56.34,124,-5,87)),
    ((56.34,175,-1,87),(61.24,162,0,91)),
    ((61.24,160,1,98),(63.6,153,6,103),(68.4,135,7,96),
     (71.9,137,8,96),(76.,159,3,100),(81.32,171,-4,94)),
    ((81.32,194,0,75),(90.22,181,-3,79)),
    ((90.22,137,-4,86),(98.78,145,-6,78)),
    ((98.78,170,1,100),(110.04,163,-5,108)),
    ((110.04,225,3,99),(115.1,209,-1,92)),
    ((115.1,153,-4,96),(127.34,177,-3,107)),
    ((127.34,73,-3,97),(136.,88,-8,92)),
    ((136.,181,-2,84),(146.43,166,1,92)),
    ((146.43,131,-2,92),(156.74,150,-1,99)),
    ((156.74,169,-4,113),(169.,176,0,103)),
    ((169.,208,0,94),(179.,226,4,102)),
    ((179.,162,-6,91),(194.,160,-2,112)),
    ((194.,69,2,98),(213.3,33,6,91)),
)


def pose(seconds):
    take=TAKES[max(0,bisect.bisect_right([t[0][0] for t in TAKES],seconds)-1)]
    n=min(len(take)-2,max(0,bisect.bisect_right([t[0] for t in take],seconds)-1))
    a,b=take[n:n+2]
    x=min(1.,max(0.,(seconds-a[0])/(b[0]-a[0])))
    ease=x*x*(3-2*x)
    return tuple(s+ease*(t-s) for s,t in zip(a[1:],b[1:]))


def develop(source,scratch,length):
    camera=scratch/'camera.bin'
    camera.write_bytes(b''.join(struct.pack('=fff',*pose(i/FPS)) for i in range(math.ceil(length*FPS)+2)))
    dest=scratch/'shore.mp4'
    ff=['ffmpeg','-v','error','-threads','1','-filter_threads','1','-nostdin']
    decode=ff+['-i',source,'-an','-vf',f'fps={FPS},v360=input=eac:output=equirect:interp=cubic:w=1792:h=896,format=rgb24',
               '-f','rawvideo','-']
    encode=ff+['-f','rawvideo','-pix_fmt','rgb24','-s','960x540','-r',str(FPS),'-i','-','-i',source,
               '-map','0:v:0','-map','1:a:0','-map_metadata','-1','-map_chapters','-1','-c:v','libx264',
               '-preset','veryfast','-crf','15','-threads','2','-pix_fmt','yuv420p','-c:a','copy','-movflags','+faststart',dest]
    with subprocess.Popen(decode,stdout=subprocess.PIPE) as reader:
        try:
            with subprocess.Popen([root/'panorama',camera,home/'.build/on-air'],stdin=reader.stdout,stdout=subprocess.PIPE) as lens:
                reader.stdout.close()
                try:
                    subprocess.run(encode,stdin=lens.stdout,check=True)
                    if lens.wait() or reader.wait():raise RuntimeError('Incomplete 360 print')
                finally:lens.stdout.close()
        finally:reader.stdout.close()
    return dest


def existing_print(inbox,note,identity):
    """Resume between expensive projection and Vision without trusting a name."""
    if not note.is_file():return None
    try:
        saved=json.loads(note.read_text())
        if saved.get('identity')!=identity:return None
        prefix=saved['prefix']
        if not isinstance(prefix,str) or len(prefix)!=11 or not prefix.startswith('LCL_'):return None
        if not all(c.isascii() and (c.isalnum() or c in '-_') for c in prefix[4:]):return None
        file=inbox/(prefix+'.mp4')
        if file.is_symlink() or not file.is_file() or digest(file).hex()!=saved['stamp']:return None
        if prefix!='LCL_'+base64.urlsafe_b64encode(bytes.fromhex(saved['stamp'])).decode()[:7]:return None
        return file
    except (AttributeError,KeyError,ValueError,TypeError,OSError):
        return None


def camera_print(source,folder,length):
    progress=folder/(SOURCE+'-camera.json')
    identity=[digest(source).hex(),digest(root/'panorama').hex(),
              hashlib.sha256(json.dumps([FPS,TAKES]).encode()).hexdigest()]
    prior=existing_print(root/'inbox',progress,identity)
    if prior:return prior
    with TemporaryDirectory(dir=folder) as directory:
        dest=develop(source,Path(directory),length)
        if abs(probe(dest)['length']-length)>.1 or digest(source).hex()!=identity[0]:
            raise ValueError('Changed or incomplete source')
        stamp=digest(dest)
        prefix='LCL_'+base64.urlsafe_b64encode(stamp).decode()[:7]
        file=root/'inbox'/(prefix+'.mp4')
        if file.exists():
            if file.is_symlink() or digest(file)!=stamp:raise ValueError('Local print ID conflict')
        else:os.link(dest,file)
        save(progress,dict(identity=identity,prefix=prefix,stamp=stamp.hex()))
        return file


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--install',action='store_true',help='Publish after reviewing the local cut')
    args=p.parse_args()
    os.umask(0o077)
    folder=root/'prints'
    folder.mkdir(exist_ok=True)
    note=folder/(SOURCE+'-shore.json')
    source=root/'inbox'/(SOURCE+'.mp4')
    with (root/'attach.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        tracks=json.loads(queue.read_text())
        songs=[r for r in tracks if r['title'].casefold()=='efecto' and 'bad bunny' in r['artist'].casefold()]
        if len(songs)!=1:p.error('Select the local studio recording of Efecto')
        item=songs[0]
        if args.install:
            data=json.loads(note.read_text())
            if data['cut'].get('panoramaSource')!=SOURCE or data['cut'].get('fileKey')!=item['sha']:
                p.error('Review the new source before install')
            pause_for_playback()
            install(root,item,data['cut'],data['check'],data['info'])
            print('Installed',item['id'],flush=True)
            return
        meta=probe(source)
        if (meta['width'],meta['height'])!=(1280,720) or abs(meta['length']-213.246)>.2:
            p.error('The camera path needs the reviewed EAC master')
        preliminary,stats=analyze(item,SOURCE,source)
        safe_edit(preliminary,stats)
        print('Original sphere',preliminary['coverage'],stats['p90MS'],flush=True)
        pause_for_playback()
        file=camera_print(source,folder,meta['length'])
        prefix=file.stem
        after=measure(file)
        print('Camera',after,flush=True)
        if abs(after['frames']-meta['length']*FPS)>1:p.error('Incomplete print')
        cut,check=analyze(item,prefix,file)
        safe_edit(cut,check)
        if abs(cut['coverage']-preliminary['coverage'])>.01:p.error('Original clock lost in print')
        cut.update(panoramaSource=SOURCE)
        info=generate(prefix,file,cut)
        if info['cameraIssue']:p.error(info['cameraIssue'])
        program(item,cut)
        for_import(prefix,file,info)
        save(note,dict(cut=cut,check=check,info=info,output=after))
        print('Ready to review',prefix,cut['coverage'],check['p90MS'],flush=True)


if __name__=='__main__':main()
