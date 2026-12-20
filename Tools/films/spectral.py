"""Independent multiband match for retimed, remastered and dubbed editions.

Measure clock drift from groups of related hits. The fallback requires
sustained evidence and uses none of the artist, title or lyric metadata.
Timing is in seconds on the local DJ deck and the video respectively.
"""
import math
from statistics import median

import numpy as np
from scipy import fft,ndimage,signal

HZ=100


def features(pcm):
    # 18 overlapping bands, only changes within a band. A broadcast limiter,
    # changed polarity or a remastered bass channel can alter a raw waveform.
    _,_,s=signal.stft(pcm,fs=2400,nperseg=128,noverlap=104,padded=False)
    bands=np.log(np.abs(s[1:55])+1.e-5)
    bands-=ndimage.gaussian_filter1d(bands,21,axis=1)
    bands=ndimage.gaussian_filter1d(bands,1.85,axis=0)[::3]
    return np.clip(ndimage.gaussian_filter1d(bands,1.4,axis=1),-2.5,2.5).astype('f')


def matches(x,y,scale,width,step):
    """Find independent centered witnesses under a proposed speed ratio."""
    n=round(width*HZ)
    if scale!=1:
        y=ndimage.zoom(y,(1.,1/scale),order=1)
    if min(x.shape[1],y.shape[1])<n:return []
    size=fft.next_fast_len(y.shape[1]+n,real=True)
    spectrum=fft.rfft(y,size)
    power=np.concatenate(([0.],np.cumsum(np.sum(y*y,axis=0),dtype=np.float64)))
    inv=1/np.sqrt(np.maximum(power[n:]-power[:-n],n*.05))
    starts=list(range(0,x.shape[1]-n+1,round(step*HZ)))
    if starts[-1]+n+HZ<x.shape[1]:starts.append(x.shape[1]-n)
    out=[]
    for i in starts:
        section=x[:,i:i+n]
        rms=math.sqrt(float(np.sum(section*section)))
        if rms<math.sqrt(n*.1):continue
        product=np.sum(spectrum*fft.rfft(section[:,::-1],size),axis=0)
        score=fft.irfft(product,size)[n-1:y.shape[1]]*inv/rms
        j=int(np.argmax(score))
        if score[j]<.28:continue
        delta=0.
        if 0<j<len(score)-1:
            bot=2*score[j]-score[j-1]-score[j+1]
            if bot>1.e-7:delta=float((score[j+1]-score[j-1])/(2.*bot))
        out.append(((i+n*.5)/HZ,(j+n*.5+delta)*scale/HZ,float(score[j])))
    return out


def drift(points,guess):
    # A single offset can support one repeated hook. Only clocks with
    # several independent votes across more than 18 s are credible.
    peaks={}
    for i,(t,v,_) in enumerate(points):
        for a,b,_ in points[i+1:]:
            if a-t<18:continue
            speed=(b-v)/(a-t)
            if abs(speed-guess)>.022 or not .895<speed<1.105:continue
            key=round(speed*1750)
            peaks.setdefault(key,[]).append(speed)
    if not peaks:return guess,0
    def window(key):
        return peaks.get(key-1,[])+peaks.get(key,[])+peaks.get(key+1,[])
    candidates=max((window(key) for key in peaks),key=len)
    return (median(candidates),len(candidates)) if len(candidates)>=3 else (guess,0)


def spans(points,speed,seconds,length):
    # Match a whole interval, never a single transient. Only join
    # consecutive witnesses when they share the same validated offset.
    groups=[]
    for t,v,q in points:
        if q<.52:continue
        b=v-speed*t
        if groups and abs(b-median(groups[-1][2]))<.085 and t-groups[-1][1]<9.5:
            groups[-1][1]=t
            groups[-1][2].append(b)
            groups[-1][3].append(q)
        else:groups.append([t,t,[b],[q]])
    keep=[r for r in groups if len(r[2])>=3 and median(r[3])>.60]
    segments=[]
    scores=[]
    for k,(a,b,offsets,conf) in enumerate(keep):
        shift=median(offsets)
        if np.quantile(np.abs(np.array(offsets)-shift),.90)>.05:continue
        lo=max(0.,a-3.25,-shift/speed)
        hi=min(seconds,b+3.25,(length-shift)/speed)
        if k and a-keep[k-1][1]<7:lo=max(lo,(a+keep[k-1][1])*.5)
        if k+1<len(keep) and keep[k+1][0]-b<7:hi=min(hi,(b+keep[k+1][0])*.5)
        if hi-lo<9.5:continue
        scores.extend(conf)
        segments.append([round(lo,4),round(hi,4),round(speed,9),round(shift,5)])
    coverage=sum(p[1]-p[0] for p in segments)/seconds
    quality=median(scores) if scores else 0.
    if len(scores)<9 or coverage<.60 or quality<.62:return None
    return segments,round(coverage,4),round(quality,4),''


def recover(song,film,seconds):
    x,y=features(song),features(film)
    # Speed offsets range from regional frame-rate conversions to
    # time-stretched remasters whose pitch was held constant.
    candidate=None
    for guess in (1.,.96,25/24):
        evidence=matches(x,y,guess,11,max(8.,seconds/27))
        speed,support=drift(evidence,guess)
        if not support:continue
        dense=matches(x,y,speed,7,3)
        refined,count=drift(dense,speed)
        if count>=6 and abs(refined-speed)<.002:speed=refined
        if abs(guess-speed)<.000035:speed=guess
        result=spans(dense,speed,seconds,len(film)/2400)
        if result and (candidate is None or result[1]*result[2]>candidate[1]*candidate[2]):
            candidate=result
        if candidate and candidate[2]>.75:break
    return candidate
