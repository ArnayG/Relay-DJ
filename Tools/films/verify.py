"""Measure picture/audio offsets at independent points inside every aligned shot."""
import argparse
import json
import os
from pathlib import Path

import numpy as np
from scipy import fft

from spectral import features, HZ
from search import directory as root, queue, pause_for_playback, save

from provenance import signature


def residual(x,y,mark,scale,offset):
    # Independent of the waveform voting pass. Search ±550 ms around
    # the promised point instead of using the best hit in the whole song.
    n=round(3.6*HZ)
    a=round(mark*HZ)-n//2
    if a<0 or a+n>x.shape[1]:return
    start=(a*scale+offset*HZ)
    grid=start+scale*np.arange(-55,n+55)
    if grid[0]<0 or grid[-1]>=y.shape[1]-1:return
    idx=np.floor(grid).astype(np.int64)
    delta=(grid-idx).astype('f')
    b=y[:,idx]*(1-delta)+y[:,idx+1]*delta
    target=x[:,a:a+n]
    level=float(np.sum(target*target))
    if level<n*.05:return
    power=np.concatenate(([0.],np.cumsum(np.sum(b*b,axis=0),dtype=np.float64)))
    denom=np.sqrt(np.maximum(power[n:]-power[:-n],.01)*level)
    block=fft.next_fast_len(n+b.shape[1],real=True)
    prod=(fft.rfft(b,block)*fft.rfft(target[:,::-1],block)).sum(axis=0)
    score=fft.irfft(prod,block)[n-1:b.shape[1]]/denom
    peak=int(np.argmax(score))
    shift=0.
    if 0<peak<len(score)-1:
        bot=2*score[peak]-score[peak-1]-score[peak+1]
        if bot>1.e-6:shift=(score[peak+1]-score[peak-1])/(2*bot)
    return round(mark,3),round(float((peak+shift-55)*1000/HZ),2),round(float(score[peak]),4)


def inspect(x,y,spans):
    observations=[]
    for lo,hi,scale,b in spans:
        if hi-lo<4.15:continue
        count=max(1,round((hi-lo)/7.5))
        for part in range(count):
            t=lo+2+(hi-lo-4)*(part+.5)/count
            hit=residual(x,y,t,scale,b)
            if hit is not None:observations.append(hit)
    trusted=[abs(o[1]) for o in observations if o[2]>=.41]
    n=len(trusted)
    ratio=n/max(1,len(observations))
    mid,q90=np.quantile(trusted,[.5,.9]) if n else (1e4,1e4)
    return dict(points=observations,measured=n,checked=len(observations),
                medianMS=round(float(mid),1),p90MS=round(float(q90),1),
                passed=bool(n>=5 and ratio>=.6 and mid<45 and q90<115))


def record(cut,data):
    reports=root/'checks'
    reports.mkdir(exist_ok=True)
    save(reports/(cut['fileKey']+'.json'),dict(data,stamp=signature(cut),
         videoID=cut['videoID'],fileKey=cut['fileKey']))


def main():
    from align import pcm
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ids',nargs='*',type=int)
    parser.add_argument('--pending',action='store_true',help='Check unreleased matches before the camera pass')
    parser.add_argument('--force',action='store_true')
    args=parser.parse_args()
    os.umask(0o077)
    rows={r['sha']:r for r in json.loads(queue.read_text())}
    reports=root/'checks';reports.mkdir(exist_ok=True)
    tested=good=seen=0
    offsets=[]
    if args.pending:
        from prepare import entries
        cuts=(cut for _,_,cut in entries())
    else:
        cuts=json.loads((root/'catalog.json').read_text())
    for cut in cuts:
        row=rows.get(cut['fileKey'])
        if not row or args.ids and row['id'] not in args.ids:continue
        path=reports/(row['sha']+'.json')
        data=json.loads(path.read_text()) if path.is_file() else {}
        stamp=signature(cut)
        if args.force or data.get('stamp')!=stamp:
            pause_for_playback()
            x=features(pcm(row['file']))
            y=features(pcm(root/'inbox'/(cut['videoID']+'.mp4')))
            data=inspect(x,y,cut['spans'])
            record(cut,data)
        tested+=1
        good+=int(data['passed'])
        seen+=data['checked']
        offsets.extend(abs(d) for _,d,q in data['points'] if q>=.41)
        if not data['passed']:
            print('review',row['id'],data['measured'],data['checked'],data['medianMS'],data['p90MS'],flush=True)
        elif tested%20==0:print('verified',tested,flush=True)
    q=np.quantile(offsets,[.5,.90,.99]) if offsets else ()
    print('timing checks',good,'of',tested,'points',len(offsets),'of',seen,'abs ms p50 p90 p99',q)

if __name__=='__main__':main()
