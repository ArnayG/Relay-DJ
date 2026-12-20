"""Prepare a steady, dark copy of an approved high-contrast kinetic lyric film."""
import argparse
import base64
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

import numpy as np
from scipy import signal

from align import analyze, pcm, probe, RATE
from attach import install, safe_edit
from prepare import generate
from panels import for_import
from program import program
from search import directory as root, home, pause_for_playback, queue, save


def envelopes(audio, frames):
    """Bass reflection and high-frequency sparkle at 30 fps, with soft attack."""
    samples = RATE // 30
    result = []
    for band in [(40,145),(630,1050)]:
        filtered = signal.sosfilt(signal.butter(2, band, btype='band', fs=RATE, output='sos'), audio)
        block = np.zeros(frames*samples)
        count = min(len(block), len(filtered))
        block[:count] = filtered[:count]
        rms = np.sqrt(np.mean(block.reshape(frames,samples)**2, axis=1))
        lo,hi = np.quantile(rms,[.14,.96])
        mix = np.clip((rms-lo)/max(1.e-5,hi-lo),0.,1.)
        result.append(signal.lfilter([.24], [1.,-.76], mix))
    return np.array(result,dtype='<f4').T.copy()


def changes(gray):
    """Compare adjacent frames as well as the bright fraction of the screen.

    This is a regression measurement for negative switches, never a medical
    safety certification. Small patches of flashing light can still occur.
    """
    levels = gray.mean(axis=1)
    jumps = np.abs(np.diff(levels))
    bright = (gray >= 195).mean(axis=1)
    return dict(frames=int(gray.shape[0]), maxDelta=round(float(jumps.max()),2),
                changes40=int((jumps>40).sum()), maxBright=round(float(bright.max()),4))


def measure(video):
    pause_for_playback()
    raw = subprocess.check_output(['ffmpeg','-nostdin','-v','error','-threads','1','-i',video,
        '-an','-filter_threads','1','-vf','scale=96:54:flags=area,format=gray',
        '-f','rawvideo','-pix_fmt','gray','-'],timeout=240)
    return changes(np.frombuffer(raw,np.uint8).reshape(-1,96*54))


def develop(source, design, scratch, length):
    pause_for_playback()
    dest = scratch / 'steady.mp4'
    bands = scratch / 'bands.bin'
    envelopes(pcm(source),math.ceil(length*30)+3).tofile(bands)
    ff = ['ffmpeg','-nostdin','-v','error','-threads','1','-filter_threads','1']
    decode = ff + ['-i',source,'-an','-vf','fps=30,scale=960:540:flags=area,format=gray',
                   '-f','rawvideo','-']
    # Keep the original soundtrack solely for the two offline alignment passes.
    encode = ff + ['-f','rawvideo','-pix_fmt','rgb24','-s','960x540','-r','30','-i','-',
                   '-i',source,'-map','0:v:0','-map','1:a:0','-map_metadata','-1','-map_chapters','-1',
                   '-c:v','libx264','-preset','veryfast','-crf','15','-threads','2','-pix_fmt','yuv420p',
                   '-c:a','copy','-movflags','+faststart',dest]
    with subprocess.Popen(decode,stdout=subprocess.PIPE) as reader:
        try:
            with subprocess.Popen([root/'typeprint',design,bands,home/'.build/on-air'],
                                  stdin=reader.stdout,stdout=subprocess.PIPE) as press:
                reader.stdout.close()
                try:
                    subprocess.run(encode,stdin=press.stdout,check=True)
                    if press.wait() or reader.wait():
                        raise RuntimeError('Incomplete negative or type print')
                finally:
                    press.stdout.close()
        finally:
            reader.stdout.close()
    return dest


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('track',type=int)
    p.add_argument('video')
    p.add_argument('design',choices=['foil','phosphor'])
    p.add_argument('--install',action='store_true',help='Publish after reviewing the prepared cut')
    args=p.parse_args()
    os.umask(0o077)
    if not re.fullmatch('[A-Za-z0-9_-]{11}',args.video):
        p.error('Unknown source')
    rows=json.loads(queue.read_text())
    item=next(r for r in rows if r['id']==args.track)
    if item.get('custom') or any(c['fileKey']==item['sha'] for c in json.loads((root/'catalog.json').read_text())):
        p.error('Keep the existing film')
    if not any(r['id']==args.video and 'lyric' in r['title'].lower()
               for r in json.loads((root/'search'/f'{args.track}.json').read_text())):
        p.error('Choose a lyric edition for this recording')
    source=root/'inbox'/(args.video+'.mp4')
    folder=root/'prints'
    folder.mkdir(exist_ok=True)
    note=folder/(args.video+'-'+args.design+'.json')
    with (root/'attach.lock').open('a') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        if args.install:
            data=json.loads(note.read_text())
            if (data['source']!=args.video or data['design']!=args.design or
                    data['output']['changes40'] or data['output']['maxBright']>=.38):
                p.error('Review the negative changes before release')
            pause_for_playback()
            install(root,item,data['cut'],data['check'],data['info'])
            print('Installed',item['id'],args.design)
            return
        meta=probe(source)
        if not 65<=meta['length']<=850:p.error('Bad source duration')
        preliminary,stats=analyze(item,args.video,source)
        safe_edit(preliminary,stats)
        before=measure(source)
        print('Input',before,flush=True)
        with TemporaryDirectory(dir=folder) as directory:
            dest=develop(source,args.design,Path(directory),meta['length'])
            after=measure(dest)
            print('Print',after,flush=True)
            if (after['changes40'] or after['maxBright']>=.38 or
                    abs(after['frames']-meta['length']*30)>1):
                p.error('Review the printed exposure and duration')
            prefix='LCL_'+base64.urlsafe_b64encode(hashlib.sha256(dest.read_bytes()).digest()).decode()[:7]
            file=root/'inbox'/(prefix+'.mp4')
            if file.exists():
                if file.read_bytes()!=dest.read_bytes():p.error('Local print ID conflict')
            else:os.link(dest,file)
        cut,check=analyze(item,prefix,file)
        safe_edit(cut,check)
        cut.update(typePrint=args.design,printSource=args.video)
        info=generate(prefix,file,cut)
        if info['cameraIssue']:p.error(info['cameraIssue'])
        program(item,cut)
        for_import(prefix,file,info)
        save(note,dict(cut=cut,check=check,info=info,input=before,output=after,
                       source=args.video,design=args.design))
        print('Ready to review',prefix,cut['coverage'],check['p90MS'])


if __name__=='__main__':
    main()
