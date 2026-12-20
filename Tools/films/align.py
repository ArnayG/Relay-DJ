"""Offline edit matching. Work in the album clock, never on a live deck.

Use independent whitened waveform witnesses throughout the song. Repeated
hooks can align to several places. Favor offsets supported by *other*
windows and let sustained changes in offset establish new edit segments.
"""
from pathlib import Path
import argparse, collections, json, math, os, re, subprocess, sys, time
from fractions import Fraction
import numpy as np
from scipy import signal, fft
from search import directory as root, queue, pause_for_playback, save

RATE = 2400
VERSION = 1

def pcm(p,options=()):
    a=np.frombuffer(subprocess.check_output(['ffmpeg','-nostdin','-v','error','-threads','1',
        *options,'-i',str(p),'-t','900','-map','0:a:0','-ar',str(RATE),'-ac','1','-f','f32le','-'],
        timeout=70),np.float32)
    if len(a)<RATE*24 or not np.isfinite(a).all():raise ValueError('short or invalid audio')
    return a

def probe(path):
    row=json.loads(subprocess.check_output(['ffprobe','-v','error','-select_streams','v:0',
        '-show_entries','stream=width,height,start_time,duration,codec_name,avg_frame_rate',
        '-of','json',str(path)],timeout=12))['streams'][0]
    fps=float(Fraction(row['avg_frame_rate']))
    if not (12<=fps<=61 and row['codec_name']=='h264' and 160<=row['width']<=2048 and 144<=row['height']<=1080):
        raise ValueError('unsupported video')
    return dict(width=row['width'],height=row['height'],fps=fps,length=float(row['duration']))

def filter_track(a):
    # Common low-end bass lines and kick pulses alone are not a match.
    return signal.sosfilt(signal.butter(2,155,fs=RATE,btype='highpass',output='sos'),a).astype(np.float32)

def evidence(x,original,slope,limit=None):
    y=filter_track(signal.resample(original,round(len(original)/slope)) if slope!=1 else original)
    n=4*RATE
    block=fft.next_fast_len(len(y)+n,real=True)
    spectrum=fft.rfft(y,block)
    sums=np.concatenate(([0.],np.cumsum(y*y,dtype=np.float64)))
    norm=np.sqrt(np.maximum(1e-9,sums[n:]-sums[:-n])).astype(np.float32)
    inv=1/np.maximum(norm,.18*np.median(norm)+1e-5)
    times=np.arange(0,len(x)-n+1,3*RATE)
    if limit and len(times)>limit:times=times[np.linspace(0,len(times)-1,limit).astype(int)]
    result=[]
    for p in times:
        t=float((p+n//2)/RATE)
        z=x[p:p+n]
        rms=np.sqrt(np.dot(z,z))
        if rms<.001:continue
        cc=fft.irfft(spectrum*fft.rfft(z[::-1],block),block)[n-1:len(y)]
        score=abs(cc)*inv/rms
        for _ in range(4):
            pos=int(np.argmax(score));quality=float(score[pos])
            if quality<.155:break
            result.append((t,round((pos-int(p))*slope/RATE,5),min(quality,1.)))
            score[max(0,pos-240):pos+241]=0
    return result

def clusters(points):
    votes=sorted(points,key=lambda p:p[1])
    groups=[]
    for t,off,value in votes:
        if not groups or off-groups[-1][0][1]>.072:groups.append([])
        groups[-1].append((t,off,value))
    return [g for g in groups if len(g)>=2]

def rank(groups):
    return sum(len(g)*np.median([p[2] for p in g]) for g in groups)


def quiet_edges(x,y,pieces,seconds):
    """Recover quiet intros and outros on a clock already proved by louder audio.

    The global search applies an energy floor relative to the whole song.
    Here the playback speed and offset are fixed. Require every consecutive
    1.5 s slice to agree at that offset and reject a match to silence, a
    steady tone or a different edit. Never leap over a missed slice.
    """
    if not pieces:return []
    result=[list(span) for span in pieces]
    first,last=result[0],result[-1]
    if first[0]<2 and seconds-last[1]<2:return result
    a,b=filter_track(x),filter_track(y)
    end=min(len(a),round(seconds*RATE))
    for row,side in ((first,0),(last,1)):
        lo,hi,speed,offset=row
        if speed!=1 or hi-lo<12:continue
        shift=round(offset*RATE)
        edge=round(row[side]*RATE)
        limit=max(0,-shift) if side==0 else min(end,len(b)-shift)
        if abs(edge-limit)<2*RATE:continue
        direction=-1 if side==0 else 1
        if (limit-edge)*direction<0:continue
        while direction*(limit-edge)>0:
            distance=min(abs(limit-edge),3*RATE//2)
            other=edge+direction*distance
            start=min(edge,other)
            # Overlap the last partial slice with the supported tail.
            if side and distance<RATE:start=max(0,other-RATE)
            stop=start+max(distance,RATE)
            if start+shift<0 or stop+shift>len(b) or stop>len(a):break
            one,two=a[start:stop],b[start+shift:stop+shift]
            energy=float(one@one)
            power=float(two@two)
            if min(energy,power)<len(one)*1.e-8:break
            fit=abs(float(one@two))/math.sqrt(energy*power)
            if fit<.72:break
            corr=signal.correlate(one,one,mode='full',method='fft')
            # Reject a repeatable pitch that would "fit" a nearby offset
            # almost as well as the known recording clock.
            nearby=np.max(np.abs(corr[len(one)+6:len(one)+RATE//8]))/energy
            if nearby>min(.90,fit-.065):break
            edge=other
        if abs(edge-round(row[side]*RATE))>=RATE:
            row[side]=round(max(0,min(seconds,edge/RATE)),4)
    return result


def measure(x,y,seconds):
    audio=filter_track(x)
    best=None
    for slope in (1.,.96,25/24,1/1.001,1.001,.96/1.001,25/24*1.001):
        points=evidence(audio,y,slope,13)
        score=rank(clusters(points))
        if best is None or score>best[0]:best=(score,slope)
        if score>=3.2:break
    if best[0]<.47:return [],0,0,"No reliable acoustic match"
    slope=best[1]
    groups=clusters(evidence(audio,y,slope))
    supported={}
    for g in groups:
        offset=float(np.median([p[1] for p in g]))
        for t,_,value in g:
            strength=value*(1+.18*math.log(len(g)))
            if strength>supported.get(t,(0,))[0]:
                supported[t]=(strength,offset,value)
    if len(supported)<3:return [],0,0,'Too few independent matches'
    # Competing copies of a chorus do not introduce single-window cuts.
    stamps=sorted(supported)
    runs=[]
    for i,t in enumerate(stamps):
        _,offset,v=supported[t]
        if 0<i<len(stamps)-1 and supported[stamps[i-1]][1]==supported[stamps[i+1]][1]:
            offset=supported[stamps[i-1]][1]
        if runs and offset==runs[-1][2] and t-runs[-1][1]<14:
            runs[-1][1]=t;runs[-1][3]+=1
        else:runs.append([t,t,offset,1])
    runs=[r for r in runs if r[3]>=2]
    score=float(np.median([v[2] for v in supported.values()]))
    pieces=[]
    for j,(a,b,off,count) in enumerate(runs):
        start=max(0.,a-2.5,-off/slope)
        end=min(seconds,b+2.5,(len(y)/RATE-off)/slope)
        if j==0 and a<8:start=max(0.,-off/slope)
        if j==len(runs)-1 and seconds-b<8:end=min(seconds,(len(y)/RATE-off)/slope)
        if j>0 and a-runs[j-1][1]<=7:start=max(-off/slope,(a+runs[j-1][1])/2)
        if j+1<len(runs) and runs[j+1][0]-b<=7:end=min((len(y)/RATE-off)/slope,(b+runs[j+1][0])/2)
        if end-start>=2:pieces.append([round(start,4),round(end,4),round(slope,9),round(off,5)])
    if score>=.50:pieces=quiet_edges(x,y,pieces,seconds)
    coverage=sum(r[1]-r[0] for r in pieces)/seconds
    issue='' if coverage>=.60 and score>.20 else 'Insufficient matched time'
    return pieces,round(coverage,4),round(score,4),issue

def confirm(x,y,seconds):
    # Similar periodic material can pass raw waveform correlation by voting
    # for many short offsets. Require an independent spectral check to pass
    # for the final sequence of edits, including any recovered remaster.
    from spectral import features, recover
    from verify import inspect
    primary=measure(x,y,seconds)
    candidate=None
    for result,method in ((primary,'waveform'),(None,'multiband')):
        if result is None:
            if candidate and candidate[0][2]>=.34:break
            result=recover(x,y,seconds)
        if not result or result[3]:continue
        stats=inspect(features(x),features(y),result[0])
        if stats['passed'] and (not candidate or result[1]>=candidate[0][1]-.035):
            candidate=result,method,stats
    from sequence import forward, duration
    # A strong match is sometimes the right chorus on the wrong pass.
    # Try a second, ordered fit only when frames would otherwise be lost.
    best=forward(candidate[0][0]) if candidate else []
    if not candidate or best!=candidate[0][0]:
        from backing import recover as chronological
        rate=max(best,key=lambda s:s[1]-s[0])[2] if best else 1.
        repair=chronological(features(x),features(y),seconds,len(y)/2400,rate)
        if repair and duration(repair[0][0])-duration(best)>max(1.,seconds*.008):
            return repair
    if candidate:return candidate
    return ([],0,0,primary[3] or 'Independent timing check failed'),'unmatched',None


def fingerprint(item,ident,video):
    song=Path(item['file'])
    source=video.stat()
    local=song.stat()
    return dict(videoID=ident,videoBytes=source.st_size,videoTime=source.st_mtime,
               audioBytes=local.st_size,audioTime=local.st_mtime,version=VERSION)


def analyze(item,ident,video):
    """Return a proposed edit and independent score without changing the live index."""
    stamp=fingerprint(item,ident,video)
    pause_for_playback()
    meta=probe(video)
    x,y=pcm(item['file']),pcm(video)
    (pieces,coverage,quality,issue),method,stats=confirm(x,y,item['duration'])
    info=dict(**stamp,**meta,method=method,id=item['id'],key=item['token'],fileKey=item['sha'],duration=item['duration'],
              spans=pieces,coverage=coverage,quality=quality,issue=issue)
    if stamp!=fingerprint(item,ident,video):raise ValueError("Source changed during alignment")
    return info,stats


def process(item,ident,video,force=False):
    output=root/f"align/{item['token']}.json"
    stamp=fingerprint(item,ident,video)
    if output.exists() and not force:
        data=json.loads(output.read_text())
        if all(data.get(k)==v for k,v in stamp.items()):
            from provenance import verified
            if data.get('issue') and data.get('method')=='unmatched' or verified(root,data):return
    info,stats=analyze(item,ident,video)
    if stats:
        from verify import record
        record(info,stats)
    save(output,info)
    print(item['id'],ident,len(info['spans']),info['coverage'],info['quality'],info['issue'] or 'matched',flush=True)
    return info

def main():
    parser=argparse.ArgumentParser()
    parser.add_argument("ids",nargs="*",type=int)
    parser.add_argument("--force",action='store_true')
    parser.add_argument("--follow",type=int,default=0)
    args=parser.parse_args()
    os.umask(0o077)
    last=time.time()
    while True:
        items=json.loads(queue.read_text())
        plan=json.loads((root/'plan.json').read_text())
        for item in items:
            if args.ids and item['id'] not in args.ids:continue
            ident=plan.get(str(item['id']))
            if not ident or not re.fullmatch(r'[A-Za-z0-9_-]{11}',ident):continue
            path=root/f'inbox/{ident}.mp4'
            if not path.is_file():continue
            try:
                if process(item,ident,path,args.force):last=time.time()
            except Exception as e:print('error',item['id'],type(e).__name__,str(e)[:120],flush=True)
        if args.force or time.time()-last>=args.follow:break
        time.sleep(7)

if __name__=='__main__':main()
